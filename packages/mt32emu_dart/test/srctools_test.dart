// Copyright (C) 2015-2022 Sergey V. Mikayev
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port tests for lib/src/srctools.dart and
// lib/src/sample_rate_converter.dart (munt libmt32emu 2.8.4
// srctools / InternalResampler). Synthetic sine providers only; no
// golden upstream output, because the Dart double pipeline is not
// bit-identical to upstream binary32 float (see file headers), so
// every gate below is tolerance-based.
//
// Tolerances, from first principles:
// * Frequency by zero crossings over 0.5 s: a correct resampler
//   preserves cycles, so the count must equal freq * duration.
//   A +-2% window absorbs the handful of extra/missed crossings a
//   filter-startup transient (near-zero ringing while the IIR/FIR
//   delay lines fill) can add, while still catching a wrong ratio
//   (e.g. 32k read as 48k would be off by 50%).
// * Amplitude within 3 dB after warmup: 3 dB is a factor of
//   10^(3/20) ~= 1.41 in amplitude. A correct stage passes a
//   well-in-passband 1 kHz sine at ~unity gain (observed ~0.999),
//   so 3 dB is generous headroom that still catches a dropped
//   gain factor such as the IIR interpolator's INTERPOLATOR_AMP.
// * Identity passthrough within 1% of amplitude: at equal rates
//   no filtering happens at all on this path, so the output is the
//   input up to Float32 rounding (~1e-3 relative); 1% allows either
//   the direct wrap or a unity-gain linear stage.
// * Bounded decimation: peak <= 1.5x input amplitude allows FIR
//   ripple/overshoot (~1.0 observed) while catching divergence,
//   NaN, or runaway growth; the tail-vs-head peak check catches
//   slow growth that a single peak bound could miss.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/sample_rate_converter.dart';
import 'package:mt32emu_dart/src/srctools.dart';
import 'package:test/test.dart';

/// Infinite stereo sine source at [sampleRate]: frame n is
/// `amplitude * sin(2*pi*freq*n/sampleRate)` on both channels
/// (Int16-scale float, as upstream FloatSample). The phase counter
/// is a double index, independent of any converter under test.
class _SineProvider implements FloatSampleProvider {
  _SineProvider(this.sampleRate, this.frequency, this.amplitude);

  final double sampleRate;
  final double frequency;
  final double amplitude;
  int _frame = 0;

  @override
  void getOutputSamples(Float32List outBuffer, int size) {
    for (var i = 0; i < size; i++) {
      final v =
          amplitude * math.sin(2 * math.pi * frequency * _frame / sampleRate);
      outBuffer[i * 2] = v;
      outBuffer[i * 2 + 1] = v;
      _frame++;
    }
  }
}

/// Renders [frames] frames from a fresh converter fed by a sine at
/// [sourceRate]/[frequency]/[amplitude] (both channels identical,
/// so tests read the left channel).
Float32List _render(
  double sourceRate,
  double targetRate,
  SamplerateConversionQuality quality, {
  double frequency = 1000,
  double amplitude = 10000,
  required int frames,
}) {
  final converter = ProviderSampleRateConverter(
    _SineProvider(sourceRate, frequency, amplitude),
    sourceRate,
    targetRate,
    quality,
  );
  final out = Float32List(frames * 2);
  converter.getOutputSamples(out, frames);
  return out;
}

/// Upward zero crossings of the left channel in frames
/// [startFrame, endFrame).
int _upwardCrossings(Float32List out, int startFrame, int endFrame) {
  var crossings = 0;
  for (var i = startFrame + 1; i < endFrame; i++) {
    if (out[(i - 1) * 2] <= 0 && out[i * 2] > 0) crossings++;
  }
  return crossings;
}

/// Peak |left| over frames [startFrame, endFrame); also asserts
/// every sample in range is finite.
double _peak(Float32List out, int startFrame, int endFrame) {
  var peak = 0.0;
  for (var i = startFrame; i < endFrame; i++) {
    final v = out[i * 2];
    expect(v.isFinite, isTrue, reason: 'non-finite sample at frame $i');
    peak = math.max(peak, v.abs());
  }
  return peak;
}

void main() {
  group('srctools / ProviderSampleRateConverter (internal resampler)', () {
    test('identity rate 32k->32k FASTEST passes the sine through', () {
      const rate = 32000.0;
      const frequency = 1000.0;
      const amplitude = 10000.0;
      const frames = 32000; // 1 s
      final out = _render(
        rate,
        rate,
        SamplerateConversionQuality.fastest,
        frames: frames,
      );
      // Phase and amplitude track the analytic sine within 1%.
      for (var i = 0; i < frames; i += 97) {
        final expected =
            amplitude * math.sin(2 * math.pi * frequency * i / rate);
        expect(
          (out[i * 2] - expected).abs(),
          lessThan(0.01 * amplitude),
          reason: 'frame $i',
        );
        expect(
          (out[i * 2 + 1] - expected).abs(),
          lessThan(0.01 * amplitude),
          reason: 'frame $i R',
        );
      }
      expect(_peak(out, 0, frames), closeTo(amplitude, 0.01 * amplitude));
    });

    test('32k->48k GOOD keeps a 1 kHz sine at 1 kHz and ~unity gain', () {
      const targetRate = 48000.0;
      const frequency = 1000.0;
      const amplitude = 10000.0;
      const frames = 24000; // 0.5 s at 48 kHz
      const warmup = 4800; // first 0.1 s: delay lines filling
      final out = _render(
        32000,
        targetRate,
        SamplerateConversionQuality.good,
        frames: frames,
      );
      final duration = (frames - warmup) / targetRate;
      final crossings = _upwardCrossings(out, warmup, frames);
      final expected = frequency * duration;
      expect(
        crossings,
        closeTo(expected, 0.02 * expected),
        reason: 'crossings=$crossings expected~$expected',
      );
      // Within 3 dB (factor 1.41) after warmup; observed ~0.9998.
      final peak = _peak(out, warmup, frames);
      expect(peak, greaterThan(amplitude / 1.41));
      expect(peak, lessThan(amplitude * 1.41));
    });

    test('48k->32k GOOD decimation is finite and bounded (no growth)', () {
      const amplitude = 10000.0;
      const frames = 16000; // 0.5 s at 32 kHz
      final out = _render(
        48000,
        32000,
        SamplerateConversionQuality.good,
        frames: frames,
      );
      final headPeak = _peak(out, 0, frames ~/ 4);
      final tailPeak = _peak(out, frames - frames ~/ 4, frames);
      expect(headPeak, lessThan(1.5 * amplitude));
      expect(
        tailPeak,
        lessThanOrEqualTo(headPeak * 1.2),
        reason: 'tail $tailPeak vs head $headPeak',
      );
      // Still a 1 kHz sine: 500 cycles in 0.5 s, +-2% as above.
      final crossings = _upwardCrossings(out, 3200, frames);
      final expected = 1000 * (frames - 3200) / 32000;
      expect(crossings, closeTo(expected, 0.02 * expected));
    });

    test('requesting far more than warmup/buffer produces finite samples', () {
      // 96000 frames (2 s at 48 kHz) in a single call: several times
      // the 4096-frame cascade chunk and any filter warmup.
      const frames = 96000;
      final out = _render(
        32000,
        48000,
        SamplerateConversionQuality.good,
        frames: frames,
      );
      final peak = _peak(out, 0, frames); // asserts finiteness throughout
      expect(peak, lessThan(1.5 * 10000));
      expect(peak, greaterThan(0.5 * 10000));
    });

    test('FASTEST and BEST produce different outputs', () {
      const frames = 48000; // 1 s at 48 kHz
      final fastest = _render(
        32000,
        48000,
        SamplerateConversionQuality.fastest,
        frames: frames,
      );
      final best = _render(
        32000,
        48000,
        SamplerateConversionQuality.best,
        frames: frames,
      );
      var maxDiff = 0.0;
      for (var i = 0; i < fastest.length; i++) {
        maxDiff = math.max(maxDiff, (fastest[i] - best[i]).abs());
      }
      // Different filters/group delays must show up well above any
      // rounding noise; observed maxDiff ~= full amplitude.
      expect(maxDiff, greaterThan(0.05 * 10000));
    });

    test('oversampled bypass: 96k->48k GOOD keeps 1 kHz at ~unity gain', () {
      // Exercises the InternalResampler oversampled branch
      // (sourceSampleRate == 96000, target >= 0.5 * source): a
      // single windowed-sinc stage, no IIR stages.
      const frames = 24000; // 0.5 s at 48 kHz
      const warmup = 4800;
      final out = _render(
        96000,
        48000,
        SamplerateConversionQuality.good,
        frames: frames,
      );
      final crossings = _upwardCrossings(out, warmup, frames);
      final expected = 1000 * (frames - warmup) / 48000;
      expect(crossings, closeTo(expected, 0.02 * expected));
      final peak = _peak(out, warmup, frames);
      expect(peak, greaterThan(10000 / 1.41));
      expect(peak, lessThan(10000 * 1.41));
    });

    test('small odd-sized requests still make progress and stay finite', () {
      // One frame at a time upsampling, and 7-frame chunks
      // decimating: cascade refills must not stall or spin.
      final up = ProviderSampleRateConverter(
        _SineProvider(32000, 1000, 10000),
        32000,
        48000,
        SamplerateConversionQuality.good,
      );
      final upOut = Float32List(4800 * 2);
      for (var i = 0; i < 4800; i++) {
        up.getOutputSamples(Float32List.sublistView(upOut, i * 2), 1);
      }
      expect(_peak(upOut, 480, 4800), lessThan(1.5 * 10000));

      final down = ProviderSampleRateConverter(
        _SineProvider(48000, 1000, 10000),
        48000,
        32000,
        SamplerateConversionQuality.good,
      );
      final downOut = Float32List(3200 * 2);
      var done = 0;
      while (done < 3200) {
        final chunk = math.min(7, 3200 - done);
        down.getOutputSamples(
          Float32List.sublistView(downOut, done * 2),
          chunk,
        );
        done += chunk;
      }
      expect(_peak(downOut, 320, 3200), lessThan(1.5 * 10000));
    });

    test('ResamplerModel factory: identity returns the source itself', () {
      final source = _SineProvider(32000, 1000, 10000);
      expect(
        identical(
          ResamplerModel.createResamplerModel(
            source,
            32000,
            32000,
            ResamplerModelQuality.good,
          ),
          source,
        ),
        isTrue,
      );
      // freeResamplerModel is a no-op in Dart (GC); must not throw.
      ResamplerModel.freeResamplerModel(source, source);
      // Passband fractions retained by the IIR qualities (upstream
      // getPassbandFractionForQuality): exact table values.
      expect(IIRResampler.getPassbandFractionForQuality(IIRQuality.fast), 0.5);
      expect(
        IIRResampler.getPassbandFractionForQuality(IIRQuality.good),
        0.7708,
      );
      expect(
        IIRResampler.getPassbandFractionForQuality(IIRQuality.best),
        0.9524,
      );
      expect(IIRResampler.getPassbandFractionForQuality(IIRQuality.custom), 0);
    });

    test('SincResamplerUtils rational factors and KaizerWindow helpers', () {
      // 48k -> 64k reduces by gcd 16000 to up=4, down=3.
      final (up1, down1) = SincResamplerUtils.computeResampleFactors(
        48000,
        64000,
        128,
      );
      expect(up1, 4);
      expect(down1, 3.0);
      // Inexact integer reduction falls back to phase interpolation
      // at the max upsample factor (44100 up-reduced exceeds 128).
      final (up2, down2) = SincResamplerUtils.computeResampleFactors(
        96000,
        44100,
        128,
      );
      expect(up2, 128);
      expect(down2, closeTo(128 * 96000 / 44100, 1e-9));
      expect(SincResamplerUtils.greatestCommonDivisor(48000, 32000), 16000);
      expect(KaizerWindow.bessel(0), 1.0);
      expect(KaizerWindow.estimateBeta(106), closeTo(0.1102 * 97.3, 1e-12));
    });
  });
}
