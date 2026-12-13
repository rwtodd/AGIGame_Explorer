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
// Scale note: upstream's Synth float output is normalised
// ( Synth::convertSample(float) multiplies by 32768), and the
// internal resampler passes that scale through untouched
// (resampling is linear). This port's srctools stages are likewise
// scale-invariant, so the Synth-backed converter below feeds
// synth.renderFloat output straight to the resampler model.
// [ProviderSampleRateConverter] keeps the older provider-based
// shape whose samples are Int16-scale (see srctools.dart); the
// scale only matters to whoever consumes the converted float
// buffer, and [SampleRateConverter.getOutputSamplesInt] applies
// the upstream convertSample scaling either way.

import 'dart:typed_data';

import 'enumerations.dart';
import 'srctools.dart';
import 'synth.dart';

/// Port of upstream `InternalResampler::createModel`
/// (InternalResampler.cpp): selects the float sample provider
/// model for [source] at [sourceSampleRate] converted to
/// [targetSampleRate] at [quality].
///
/// Oversampled bypass: upstream detects oversampled mode by
/// comparing the synth stereo output rate against
/// `Synth::getStereoOutputSampleRate(AnalogOutputMode_OVERSAMPLED)`,
/// which is 96000 Hz. In oversampled mode with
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
class ProviderSampleRateConverter {
  /// Creates a converter from [source] (samples at
  /// [sourceSampleRate]) to [targetSampleRate] at [quality].
  ///
  /// Identity rates wrap [source] directly, mirroring upstream's
  /// `useSynthDelegate` path; otherwise the internal-resampler
  /// model selection of [_createModel] applies, including the
  /// 96000 Hz oversampled bypass.
  ProviderSampleRateConverter(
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

/// Port of upstream `InternalResampler::SynthWrapper`
/// (InternalResampler.cpp): adapts a [Synth] to the srctools
/// [FloatSampleProvider] interface by rendering float frames from
/// it. Samples keep the synth float scale (normalised, upstream
/// `Synth` float-buffer convention).
class _SynthFloatProvider implements FloatSampleProvider {
  _SynthFloatProvider(this._synth);

  final Synth _synth;

  @override
  void getOutputSamples(Float32List outBuffer, int size) {
    _synth.renderFloat(outBuffer, size);
  }
}

/// Upstream `Synth::convertSample(float)` (Synth.h):
/// `clipSampleEx(Bit32s(sample * 32768.0f))` -- scale by 32768,
/// truncate toward zero (the C++ float-to-int cast), then clamp to
/// [-32768, 32767] (`clipSampleEx(Bit32s)`). Computed in double
/// without per-op binary32 rounding, per the package convention.
int _convertSampleFloatToInt(double sample) {
  final scaled = sample * 32768.0;
  if (scaled >= 32768.0) return 32767;
  if (scaled <= -32769.0) return -32768;
  return scaled.truncate();
}

/// Port of upstream `SampleRateConverter` (SampleRateConverter.h /
/// .cpp): converts a [Synth]'s stereo output to a target sample
/// rate through the internal resampler (`InternalResampler`).
///
/// When the synth's stereo output rate already equals
/// [targetSampleRate], upstream's `useSynthDelegate` path bypasses
/// all conversion and renders straight from the synth; this port
/// mirrors that (including for the integer overload, which then
/// stays bit-identical to a direct `Synth.render`).
///
/// Timestamp conversions follow upstream exactly: the ratio is
/// `SAMPLE_RATE / targetSampleRate` with `SAMPLE_RATE` the internal
/// synth mixing rate (32000 Hz, [mt32emuSampleRate]), not the
/// synth's analog stereo output rate.
class SampleRateConverter {
  /// Creates a converter pulling from [synth], converting to
  /// [targetSampleRate] at [quality].
  ///
  /// Throws [ArgumentError] for a non-positive or NaN target rate
  /// (upstream divides by it; the ratio would be meaningless).
  factory SampleRateConverter(
    Synth synth,
    double targetSampleRate,
    SamplerateConversionQuality quality,
  ) {
    if (targetSampleRate <= 0 || targetSampleRate.isNaN) {
      throw ArgumentError.value(
        targetSampleRate,
        'targetSampleRate',
        'must be positive',
      );
    }
    return SampleRateConverter._(synth, targetSampleRate, quality);
  }

  SampleRateConverter._(
    Synth synth,
    double targetSampleRate,
    SamplerateConversionQuality quality,
  ) : _synth = synth,
      _targetSampleRate = targetSampleRate,
      _synthInternalToTargetSampleRateRatio =
          mt32emuSampleRate / targetSampleRate,
      _useSynthDelegate = synth.getStereoOutputSampleRate() == targetSampleRate,
      _model = _SynthFloatProvider(synth) {
    if (!_useSynthDelegate) {
      // Initialized in the body because the model needs the synth
      // stereo rate, already read for the delegate check above.
      _model = _createModel(
        _SynthFloatProvider(synth),
        synth.getStereoOutputSampleRate().toDouble(),
        targetSampleRate,
        quality,
      );
    }
  }

  final Synth _synth;
  final double _targetSampleRate;
  final double _synthInternalToTargetSampleRateRatio;
  final bool _useSynthDelegate;
  // Non-final: the resampling model replaces the direct provider
  // in the constructor body when not delegating.
  FloatSampleProvider _model;

  /// The target (output) sample rate, in Hz.
  double get targetSampleRate => _targetSampleRate;

  /// Whether output delegates straight to the synth (synth stereo
  /// output rate == [targetSampleRate] at construction time).
  bool get useSynthDelegate => _useSynthDelegate;

  /// Fills the first [length] stereo frames of [buffer] at the
  /// target sample rate with converted float samples pulled from
  /// the synth (upstream `getOutputSamples(float*, length)`).
  void getOutputSamples(Float32List buffer, int length) {
    if (length < 0) {
      throw ArgumentError.value(length, 'length', 'must not be negative');
    }
    if (buffer.length < length * 2) {
      throw ArgumentError.value(
        buffer.length,
        'buffer',
        'must hold at least length*2 (${length * 2}) samples',
      );
    }
    _model.getOutputSamples(buffer, length);
  }

  /// Fills the first [length] stereo frames of [buffer] at the
  /// target sample rate with converted 16-bit samples (upstream
  /// `getOutputSamples(Bit16s*, length)`).
  ///
  /// The delegate path renders integers directly from the synth.
  /// Otherwise samples are produced as floats in chunks of at most
  /// [maxSamplesPerRun] frames (upstream `MAX_SAMPLES_PER_RUN`) and
  /// converted with upstream `Synth::convertSample` semantics.
  void getOutputSamplesInt(Int16List buffer, int length) {
    if (length < 0) {
      throw ArgumentError.value(length, 'length', 'must not be negative');
    }
    if (buffer.length < length * 2) {
      throw ArgumentError.value(
        buffer.length,
        'buffer',
        'must hold at least length*2 (${length * 2}) samples',
      );
    }
    if (_useSynthDelegate) {
      _synth.render(buffer, length);
      return;
    }
    final floatBuffer = Float32List(maxSamplesPerRun * 2);
    var remaining = length;
    var outPos = 0;
    while (remaining > 0) {
      final size = remaining < maxSamplesPerRun ? remaining : maxSamplesPerRun;
      final chunk = Float32List.sublistView(floatBuffer, 0, size * 2);
      getOutputSamples(chunk, size);
      for (var i = 0; i < size * 2; i++) {
        buffer[outPos++] = _convertSampleFloatToInt(chunk[i]);
      }
      remaining -= size;
    }
  }

  /// Returns the number of samples produced at the internal synth
  /// sample rate (32000 Hz) that correspond to [outputTimestamp]
  /// samples at the target sample rate (upstream
  /// `convertOutputToSynthTimestamp`).
  double convertOutputToSynthTimestamp(double outputTimestamp) {
    return outputTimestamp * _synthInternalToTargetSampleRateRatio;
  }

  /// Returns the number of samples at the target sample rate that
  /// correspond to [synthTimestamp] samples at the internal synth
  /// sample rate (32000 Hz) (upstream
  /// `convertSynthToOutputTimestamp`).
  double convertSynthToOutputTimestamp(double synthTimestamp) {
    return synthTimestamp / _synthInternalToTargetSampleRateRatio;
  }

  /// Returns the [AnalogOutputMode] whose stereo output signal may
  /// retain its full frequency spectrum at [targetSampleRate]
  /// (upstream `getBestAnalogOutputMode`): oversampled above the
  /// accurate rate, accurate above the coarse rate, coarse
  /// otherwise. Rates use the upstream table
  /// {digitalOnly: 32000, coarse: 32000, accurate: 48000,
  /// oversampled: 96000}.
  static AnalogOutputMode getBestAnalogOutputMode(double targetSampleRate) {
    if (48000 < targetSampleRate) {
      return AnalogOutputMode.oversampled;
    } else if (32000 < targetSampleRate) {
      return AnalogOutputMode.accurate;
    }
    return AnalogOutputMode.coarse;
  }

  /// Returns the output sample rate supported by this (internal
  /// resampler) implementation closest to [desiredSampleRate]:
  /// the desired rate itself when positive, else 0 (upstream
  /// `getSupportedOutputSampleRate` for the internal-resampler
  /// build).
  static double getSupportedOutputSampleRate(double desiredSampleRate) {
    return desiredSampleRate > 0 ? desiredSampleRate : 0;
  }
}
