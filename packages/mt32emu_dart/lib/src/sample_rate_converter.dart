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
// Pure-Dart port of SampleRateConverter.h/.cpp and
// srchelper/InternalResampler.h/.cpp from munt libmt32emu 2.8.4.
//
// Backend selection: upstream SampleRateConverter.cpp picks exactly
// one delegate backend at compile time -- SoxrAdapter with
// MT32EMU_WITH_LIBSOXR_RESAMPLER, SamplerateAdapter with
// MT32EMU_WITH_LIBSAMPLERATE_RESAMPLER, else InternalResampler with
// MT32EMU_WITH_INTERNAL_RESAMPLER. The reference FFI build defines
// MT32EMU_WITH_INTERNAL_RESAMPLER, so this port implements the
// internal path only. SamplerateAdapter and SoxrAdapter are
// external-lib adapters (libsamplerate / libsoxr over FFI) and are
// deliberately not ported; there is no FFI in this package.
//
// Float semantics: upstream computes in C++ float (binary32); Dart
// computes in double (binary64) and this port does NOT add
// per-operation rounding to binary32. Results may therefore differ
// from upstream float in the last bits; verification gates for this
// code are tolerance-based, not bit-exact.
//
// Deviations forced by the Dart host API (see srctools.dart for the
// cursor/buffer conventions):
// * Upstream SampleRateConverter takes a Synth& and pulls from it
//   through a SynthWrapper; here the constructor takes any
//   FloatSampleProvider plus its source sample rate, so the integer
//   core can feed it without a Synth. Because `useSynthDelegate`
//   upstream bypasses all conversion when the synth rate already
//   equals the target rate, an identity-rate converter here wraps
//   the source directly (no resampler stage at all).
// * Upstream's Bit16s getOutputSamples overload (float conversion
//   via Synth::convertSample) is not ported; callers convert.
// * Upstream's static getBestAnalogOutputMode /
//   getSupportedOutputSampleRate and the timestamp conversions are
//   not ported: they are Synth-bound helpers outside the brief for
//   this file. The internal-resampler build returns the desired
//   rate (or 0) upstream, which callers can trivially reproduce.

import 'dart:typed_data';

import 'enumerations.dart';
import 'srctools.dart';

/// Port of upstream `InternalResampler::createModel`
/// (InternalResampler.cpp): selects the float sample provider
/// model for [source] at [sourceSampleRate] converted to
/// [targetSampleRate] at [quality].
///
/// Oversampled bypass: upstream detects oversampled mode by
/// comparing the synth stereo output rate against
/// `Synth::getStereoOutputSampleRate(AnalogOutputMode_OVERSAMPLED)`,
/// which is 96000 Hz. This port has no Synth, so oversampled mode
/// is decided from `sourceSampleRate == 96000` exactly, as
/// documented in the brief. In oversampled mode with
/// `0.5 * sourceSampleRate <= targetSampleRate` (and quality other
/// than FASTEST), the IIR interpolation stage (and in some cases the
/// IIR decimation stage) is bypassed by a single windowed-sinc
/// stage whose transition band runs from 20 kHz (MAX_AUDIBLE_
/// FREQUENCY) to `0.5 * sourceSampleRate + 20 kHz`.
FloatSampleProvider _createModel(
  FloatSampleProvider source,
  double sourceSampleRate,
  double targetSampleRate,
  SamplerateConversionQuality quality,
) {
  const double maxAudibleFrequency = 20000.0;
  if (quality != SamplerateConversionQuality.fastest) {
    // Decide oversampled mode from the source rate (96000 Hz is the
    // upstream AnalogOutputMode_OVERSAMPLED stereo output rate).
    final bool oversampledMode = sourceSampleRate == 96000;
    if (oversampledMode && (0.5 * sourceSampleRate) <= targetSampleRate) {
      // NOTE: In the oversampled mode, the transition band starts
      // at 20kHz and ends at 28kHz (for the 96 kHz source).
      final passband = maxAudibleFrequency;
      final stopband = 0.5 * sourceSampleRate + maxAudibleFrequency;
      final resamplerStage = SincResampler.createSincResampler(
        sourceSampleRate,
        targetSampleRate,
        passband,
        stopband,
        ResamplerModel.defaultDbSnr,
        ResamplerModel.defaultWindowedSincMaxUpsampleFactor,
      );
      return ResamplerModel.createResamplerModelFromStage(
        source,
        resamplerStage,
      );
    }
  }
  final modelQuality = switch (quality) {
    SamplerateConversionQuality.fastest => ResamplerModelQuality.fastest,
    SamplerateConversionQuality.fast => ResamplerModelQuality.fast,
    SamplerateConversionQuality.good => ResamplerModelQuality.good,
    SamplerateConversionQuality.best => ResamplerModelQuality.best,
  };
  return ResamplerModel.createResamplerModel(
    source,
    sourceSampleRate,
    targetSampleRate,
    modelQuality,
  );
}

/// Converts stereo float samples from a source provider at
/// [sourceSampleRate] to [targetSampleRate] in place of upstream's
/// Synth-bound `SampleRateConverter` (see file header).
///
/// [getOutputSamples] fills the first [length] stereo frames of
/// [out] (a 0-based Float32List view, Int16-scale samples), pulling
/// from the source as necessary. The model is built once in the
/// constructor ([_createModel]) and reused across calls, so filter
/// state carries over between calls exactly as upstream.
class SampleRateConverter {
  /// Creates a converter from [source] (samples at
  /// [sourceSampleRate]) to [targetSampleRate] at [quality].
  ///
  /// Identity rates wrap [source] directly, mirroring upstream's
  /// `useSynthDelegate` path; otherwise the internal-resampler
  /// model selection of [_createModel] applies, including the
  /// 96000 Hz oversampled bypass.
  SampleRateConverter(
    FloatSampleProvider source,
    double sourceSampleRate,
    double targetSampleRate,
    SamplerateConversionQuality quality,
  ) : _model = sourceSampleRate == targetSampleRate
          ? source
          : _createModel(source, sourceSampleRate, targetSampleRate, quality),
      _source = source;

  final FloatSampleProvider _source;
  final FloatSampleProvider _model;

  /// Fills the first [length] stereo frames of [out] with converted
  /// samples pulled from the source.
  void getOutputSamples(Float32List out, int length) {
    _model.getOutputSamples(out, length);
  }

  /// The wrapped source provider (upstream's synth source). Kept
  /// for parity with upstream's delegate pair; the model above is
  /// what produces output.
  FloatSampleProvider get source => _source;
}
