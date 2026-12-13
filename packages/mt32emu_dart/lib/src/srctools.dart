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
// Pure-Dart port of srctools (FloatSampleProvider.h, ResamplerStage.h,
// LinearResampler.h/.cpp, IIR2xResampler.h/.cpp, FIRResampler.h/.cpp,
// SincResampler.h/.cpp and ResamplerModel.h/.cpp) from munt libmt32emu
// 2.8.4.
//
// Float semantics: upstream computes in C++ float (binary32); Dart
// computes in double (binary64) and this port does NOT add
// per-operation rounding to binary32. Results may therefore differ
// from upstream float in the last bits; verification gates for this
// code are tolerance-based, not bit-exact.
//
// Float sample buffers are Float32List views treated as 0-based:
// callers pass a sublist view starting at the first sample to
// process, mirroring upstream's raw/cursor pointers. Samples are in
// Int16 scale (-32768..32767 interpolated as float), exactly as
// upstream FloatSample. Lengths handed to providers and stages are
// stereo frame counts, as upstream.
//
// Dart has no pass-by-reference, so upstream's
// `process(inPtr&, inLength&, outPtr&, outLength&)` becomes a pair of
// [FloatSampleCursor]s whose position/length fields the stage
// advances. Upstream's nested `Constants` structs are collapsed into
// final fields on the stage classes, and the upstream namespaces
// `SincResampler::Utils` / `SincResampler::KaizerWindow` become the
// [SincResamplerUtils] / [KaizerWindow] classes. The upstream
// memory-freeing [ResamplerModel.freeResamplerModel] is a no-op here
// (the GC owns the objects); see its doc comment.
//
// Steady state allocates nothing per sample: delay lines, taps, IIR
// buffers and the cascade buffer are preallocated in constructors,
// and cascade cursors are reused across calls.

import 'dart:math' as math;
import 'dart:typed_data';

/// Port of upstream `FloatSampleProvider` (FloatSampleProvider.h):
/// an abstract source of stereo float samples.
///
/// Upstream `getOutputSamples(FloatSample *outBuffer, unsigned int
/// size)` takes a frame count; [size] here is likewise a frame
/// count, and [outBuffer] is a 0-based view whose first `2 * size`
/// entries are filled (interleaved L, R per frame).
abstract class FloatSampleProvider {
  /// Fills the first [size] stereo frames of [outBuffer].
  void getOutputSamples(Float32List outBuffer, int size);
}

/// Mutable cursor replacing upstream's `const FloatSample *&` plus
/// `unsigned int &length` parameter pair in `ResamplerStage::process`.
///
/// [position] is the current element index into [samples] (advanced
/// by 2 per consumed/produced stereo frame); [length] is the number
/// of frames remaining. Stages decrement [length] and advance
/// [position] exactly where upstream adjusts its pointer/length
/// references.
class FloatSampleCursor {
  /// Creates a cursor over [samples] starting at element [position]
  /// with [length] frames remaining.
  FloatSampleCursor(this.samples, this.position, this.length);

  /// The buffer being read from or written to (0-based view).
  Float32List samples;

  /// Current element index into [samples].
  int position;

  /// Frames remaining.
  int length;
}

/// Port of upstream `ResamplerStage` (ResamplerStage.h): one stage
/// of a resampling cascade.
abstract class ResamplerStage {
  /// Returns a lower estimation of required number of input frames
  /// to produce the specified number of output frames.
  int estimateInLength(int outLength);

  /// Generates output samples. The cursors are adjusted in
  /// accordance with the number of samples processed.
  void process(FloatSampleCursor inSamples, FloatSampleCursor outSamples);
}

/// Upstream `LINEAR_RESAMPER_CHANNEL_COUNT` from LinearResampler.h
/// (upstream spelling retained in this comment only).
const int linearResamplerChannelCount = 2;

/// Port of upstream `LinearResampler` (LinearResampler.h/.cpp):
/// linear-interpolation resampler used at FASTEST quality.
class LinearResampler extends ResamplerStage {
  /// Upstream constructor: `inputToOutputRatio` is
  /// source/target sample rate and `position` starts at 1.0 to
  /// preload the delay line, which makes the resampler zero-phase.
  LinearResampler(double sourceSampleRate, double targetSampleRate)
    : inputToOutputRatio = sourceSampleRate / targetSampleRate,
      position = 1.0;

  /// Upstream `inputToOutputRatio`.
  final double inputToOutputRatio;

  /// Upstream `position` (fractional read position).
  double position;

  /// Upstream `lastInputSamples` delay line.
  final Float32List lastInputSamples = Float32List(linearResamplerChannelCount);

  @override
  int estimateInLength(int outLength) {
    return (outLength * inputToOutputRatio).toInt();
  }

  @override
  void process(FloatSampleCursor inSamples, FloatSampleCursor outSamples) {
    if (inSamples.length == 0) return;
    while (outSamples.length > 0) {
      while (1.0 <= position) {
        position--;
        inSamples.length--;
        for (var chIx = 0; chIx < linearResamplerChannelCount; ++chIx) {
          lastInputSamples[chIx] = inSamples.samples[inSamples.position++];
        }
        if (inSamples.length == 0) return;
      }
      for (var chIx = 0; chIx < linearResamplerChannelCount; chIx++) {
        outSamples.samples[outSamples.position++] =
            lastInputSamples[chIx] +
            position *
                (inSamples.samples[inSamples.position + chIx] -
                    lastInputSamples[chIx]);
      }
      outSamples.length--;
      position += inputToOutputRatio;
    }
  }
}

/// Upstream `IIR_RESAMPER_CHANNEL_COUNT` from IIR2xResampler.h
/// (upstream spelling retained in this comment only).
const int iirChannelCount = 2;

/// Upstream `IIR_SECTION_ORDER` from IIR2xResampler.h.
const int iirSectionOrder = 2;

/// Port of upstream `IIRResampler::Quality` (IIR2xResampler.h).
///
/// Upstream values are `CUSTOM`, `FAST`, `GOOD`, `BEST`; the
/// codebase convention (see enumerations.dart) renames them to
/// lower camel case.
enum IIRQuality {
  /// Used when providing custom IIR filter coefficients.
  custom,

  /// Fast elliptic filter, symmetric ripple: N=8, Ap=As=-99 dB,
  /// fp=0.125, fs=0.25 (in terms of sample rate).
  fast,

  /// Average elliptic filter, symmetric ripple: N=12, Ap=As=-106 dB,
  /// fp=0.193, fs=0.25 (in terms of sample rate).
  good,

  /// Sharp elliptic filter, symmetric ripple: N=18, Ap=As=-106 dB,
  /// fp=0.238, fs=0.25 (in terms of sample rate).
  best,
}

/// Port of upstream `IIRSection` (IIR2xResampler.h): non-trivial
/// coefficients of a 2nd-order section of a parallel bank (the
/// zero-order numerator coefficient is always zero and the
/// zero-order denominator coefficient is always unity upstream).
class IIRSection {
  /// Creates a section with the given coefficients.
  const IIRSection(this.num1, this.num2, this.den1, this.den2);

  /// First numerator coefficient.
  final double num1;

  /// Second numerator coefficient.
  final double num2;

  /// First denominator coefficient.
  final double den1;

  /// Second denominator coefficient.
  final double den2;
}

// Upstream file-static IIR coefficients (IIR2xResampler.cpp),
// transliterated as doubles (see the float-semantics note at the
// top of this file). BIAS avoids denormals degrading performance by
// using a biased input.
const double _bias = 1e-20;
const double _firBest = 0.0014313792470984;
const List<IIRSection> _sectionsBest = [
  IIRSection(
    2.85800356692148000,
    -0.2607342682253230,
    -0.602478421807085,
    0.109823442522145,
  ),
  IIRSection(
    -4.39519408383016000,
    1.4651975326003500,
    -0.533817668127954,
    0.226045921792036,
  ),
  IIRSection(
    0.86638550740991800,
    -2.1053851417898500,
    -0.429134968401065,
    0.403512574222174,
  ),
  IIRSection(
    1.67161485530774000,
    0.7963595880494520,
    -0.324989203363446,
    0.580756666711889,
  ),
  IIRSection(
    -1.19962759276471000,
    0.5873595178851540,
    -0.241486447489019,
    0.724264899930934,
  ),
  IIRSection(
    0.01631779946479250,
    -0.6282334739461620,
    -0.182766025706656,
    0.827774001858882,
  ),
  IIRSection(
    0.28404415859352400,
    0.1038619997715160,
    -0.145276649558926,
    0.898510501923554,
  ),
  IIRSection(
    -0.08105788424234910,
    0.0781551578108934,
    -0.123965846623366,
    0.947105257601873,
  ),
  IIRSection(
    -0.00872608905948005,
    -0.0222098231712466,
    -0.115056854360748,
    0.983542001125711,
  ),
];
const double _firGood = 0.000891054570268146;
const List<IIRSection> _sectionsGood = [
  IIRSection(
    2.2650157226725700,
    -0.4034180565140230,
    -0.750061486095301,
    0.157801404511953,
  ),
  IIRSection(
    -3.2788261989161700,
    1.3952152147542600,
    -0.705854270206788,
    0.265564985645774,
  ),
  IIRSection(
    0.4397975114813240,
    -1.3957634748753100,
    -0.639718853965265,
    0.435324134360315,
  ),
  IIRSection(
    0.9827040216680520,
    0.1837182774040940,
    -0.578569965618418,
    0.615205557837542,
  ),
  IIRSection(
    -0.3759752818621670,
    0.3266073609399490,
    -0.540913588637109,
    0.778264420176574,
  ),
  IIRSection(
    -0.0253548089519618,
    -0.0925779221603846,
    -0.537704370375240,
    0.925800083252964,
  ),
];
const double _firFast = 0.000882837778745889;
const List<IIRSection> _sectionsFast = [
  IIRSection(
    1.215377077431620,
    -0.35864455030878000,
    -0.972220718789242,
    0.252934735930620,
  ),
  IIRSection(
    -1.525654419254140,
    0.86784918631245500,
    -0.977713689358124,
    0.376580616703668,
  ),
  IIRSection(
    0.136094441564220,
    -0.50414116798010400,
    -1.007004471865290,
    0.584048854845331,
  ),
  IIRSection(
    0.180604082285806,
    -0.00467624342403851,
    -1.093486919012100,
    0.844904524843996,
  ),
];

/// Port of the upstream `IIRResampler` base class
/// (IIR2xResampler.h/.cpp): holds the parallel-bank coefficients
/// and the per-channel, per-section delay line (`SectionBuffer`
/// pairs) that upstream stores in its nested `Constants` struct.
abstract class IIRResampler extends ResamplerStage {
  /// Standard-quality constructor (upstream `IIRResampler(Quality)`).
  IIRResampler.quality(IIRQuality quality)
    : fir = switch (quality) {
        IIRQuality.fast => _firFast,
        IIRQuality.good => _firGood,
        IIRQuality.best => _firBest,
        IIRQuality.custom => 0.0,
      },
      sections = switch (quality) {
        IIRQuality.fast => _sectionsFast,
        IIRQuality.good => _sectionsGood,
        IIRQuality.best => _sectionsBest,
        IIRQuality.custom => const <IIRSection>[],
      },
      sectionsCount = switch (quality) {
        IIRQuality.fast => _sectionsFast.length,
        IIRQuality.good => _sectionsGood.length,
        IIRQuality.best => _sectionsBest.length,
        IIRQuality.custom => 0,
      },
      buffer = Float32List(
        iirChannelCount *
            switch (quality) {
              IIRQuality.fast => _sectionsFast.length,
              IIRQuality.good => _sectionsGood.length,
              IIRQuality.best => _sectionsBest.length,
              IIRQuality.custom => 0,
            } *
            iirSectionOrder,
      );

  /// Custom-coefficient constructor (upstream
  /// `IIRResampler(useSectionsCount, useFIR, useSections)`).
  IIRResampler.custom(
    int useSectionsCount,
    double useFIR,
    List<IIRSection> useSections,
  ) : fir = useFIR,
      sections = useSections,
      sectionsCount = useSectionsCount,
      buffer = Float32List(
        iirChannelCount * useSectionsCount * iirSectionOrder,
      );

  /// Coefficient of the 0-order FIR part (upstream `constants.fir`).
  final double fir;

  /// 2nd-order sections that comprise the parallel bank.
  final List<IIRSection> sections;

  /// Number of 2nd-order sections.
  final int sectionsCount;

  /// Delay line per channel per section: element
  /// `((ch * sectionsCount) + i) * iirSectionOrder + slot` holds
  /// slot `0`/`1` of section `i` for channel `ch`. Zero-filled, as
  /// upstream zeroes the allocation.
  final Float32List buffer;

  /// Returns the retained fraction of the passband for the given
  /// standard quality value (upstream
  /// `IIRResampler::getPassbandFractionForQuality`).
  static double getPassbandFractionForQuality(IIRQuality quality) {
    switch (quality) {
      case IIRQuality.fast:
        return 0.5;
      case IIRQuality.good:
        return 0.7708;
      case IIRQuality.best:
        return 0.9524;
      default:
        return 0;
    }
  }

  /// Upstream `calcNumerator`.
  static double calcNumerator(
    IIRSection section,
    double buffer1,
    double buffer2,
  ) {
    return section.num1 * buffer1 + section.num2 * buffer2;
  }

  /// Upstream `calcDenominator`.
  static double calcDenominator(
    IIRSection section,
    double input,
    double buffer1,
    double buffer2,
  ) {
    return input - section.den1 * buffer1 - section.den2 * buffer2;
  }
}

/// Historical name for the IIR 2x stage base, kept as an alias for
/// [IIRResampler] (upstream names the concrete stages
/// `IIR2xInterpolator` and `IIR2xDecimator`).
typedef IIR2xResampler = IIRResampler;

/// Port of upstream `IIR2xInterpolator` (IIR2xResampler.h/.cpp):
/// 2x upsampling IIR stage.
class IIR2xInterpolator extends IIRResampler {
  /// Standard-quality constructor; phase starts at 1 upstream.
  IIR2xInterpolator(super.quality) : phase = 1, super.quality();

  /// Custom-coefficient constructor.
  IIR2xInterpolator.custom(
    super.useSectionsCount,
    super.useFIR,
    super.useSections,
  ) : phase = 1,
      super.custom();

  /// Upstream `lastInputSamples`.
  final Float32List lastInputSamples = Float32List(iirChannelCount);

  /// Upstream `phase` (0 or 1).
  int phase;

  @override
  void process(FloatSampleCursor inSamples, FloatSampleCursor outSamples) {
    const double interpolatorAmp = 2.0;
    while (outSamples.length > 0 && inSamples.length > 0) {
      var bufferIx = 0;
      for (var chIx = 0; chIx < iirChannelCount; ++chIx) {
        final lastInputSample = lastInputSamples[chIx];
        final inSample = inSamples.samples[inSamples.position + chIx];
        var tmpOut = phase == 0 ? 0.0 : inSample * fir;
        for (var i = 0; i < sectionsCount; ++i) {
          final section = sections[i];
          final base = bufferIx * iirSectionOrder;
          // For 2x interpolation, calculation of the numerator
          // reduces to a single multiplication depending on phase.
          if (phase == 0) {
            final numOutSample = section.num1 * lastInputSample;
            final denOutSample = IIRResampler.calcDenominator(
              section,
              _bias + numOutSample,
              buffer[base],
              buffer[base + 1],
            );
            buffer[base + 1] = denOutSample;
            tmpOut += denOutSample;
          } else {
            final numOutSample = section.num2 * lastInputSample;
            final denOutSample = IIRResampler.calcDenominator(
              section,
              _bias + numOutSample,
              buffer[base + 1],
              buffer[base],
            );
            buffer[base] = denOutSample;
            tmpOut += denOutSample;
          }
          bufferIx++;
        }
        outSamples.samples[outSamples.position++] = interpolatorAmp * tmpOut;
        if (phase > 0) {
          lastInputSamples[chIx] = inSample;
        }
      }
      outSamples.length--;
      if (phase > 0) {
        inSamples.position += iirChannelCount;
        inSamples.length--;
        phase = 0;
      } else {
        phase = 1;
      }
    }
  }

  @override
  int estimateInLength(int outLength) {
    return outLength >> 1;
  }
}

/// Port of upstream `IIR2xDecimator` (IIR2xResampler.h/.cpp):
/// 2x downsampling IIR stage.
class IIR2xDecimator extends IIRResampler {
  /// Standard-quality constructor.
  IIR2xDecimator(super.quality) : super.quality();

  /// Custom-coefficient constructor.
  IIR2xDecimator.custom(super.useSectionsCount, super.useFIR, super.useSections)
    : super.custom();

  @override
  void process(FloatSampleCursor inSamples, FloatSampleCursor outSamples) {
    while (outSamples.length > 0 && inSamples.length > 1) {
      var bufferIx = 0;
      for (var chIx = 0; chIx < iirChannelCount; ++chIx) {
        var tmpOut = inSamples.samples[inSamples.position + chIx] * fir;
        for (var i = 0; i < sectionsCount; ++i) {
          final section = sections[i];
          final base = bufferIx * iirSectionOrder;
          // For 2x decimation, calculation of the numerator is not
          // performed for odd output samples which are to be omitted.
          tmpOut += IIRResampler.calcNumerator(
            section,
            buffer[base],
            buffer[base + 1],
          );
          buffer[base + 1] = IIRResampler.calcDenominator(
            section,
            _bias + inSamples.samples[inSamples.position + chIx],
            buffer[base],
            buffer[base + 1],
          );
          buffer[base] = IIRResampler.calcDenominator(
            section,
            _bias +
                inSamples.samples[inSamples.position + chIx + iirChannelCount],
            buffer[base + 1],
            buffer[base],
          );
          bufferIx++;
        }
        outSamples.samples[outSamples.position++] = tmpOut;
      }
      outSamples.length--;
      inSamples.length -= 2;
      inSamples.position += 2 * iirChannelCount;
    }
  }

  @override
  int estimateInLength(int outLength) {
    return outLength << 1;
  }
}

/// Upstream `FIR_INTERPOLATOR_CHANNEL_COUNT` from FIRResampler.h.
const int firInterpolatorChannelCount = 2;

/// Port of upstream `FIRResampler` (FIRResampler.h/.cpp): FIR
/// resampler stage driven by a coefficient kernel. Upstream stores
/// the kernel, factors and zero-filled ring buffer in a nested
/// `Constants` struct; here they are final fields / the copied
/// [taps] list, and the constructor parameters map one-to-one.
class FIRResampler extends ResamplerStage {
  /// Upstream constructor `(upsampleFactor, downsampleFactor,
  /// kernel, kernelLength)`. The kernel is copied, as upstream
  /// copies it, into [taps]; [kernelLength] entries are used.
  /// [phase] starts at [numberOfPhases], upstream's initial state.
  FIRResampler(
    int upsampleFactor,
    double downsampleFactor,
    Float32List kernel,
    int kernelLength,
  ) : taps = kernel.sublist(0, kernelLength),
      usePhaseInterpolation =
          downsampleFactor != downsampleFactor.floorToDouble(),
      numberOfTaps = kernelLength,
      numberOfPhases = upsampleFactor,
      phaseIncrement = downsampleFactor,
      delayLineMask = _delayLineMaskFor(kernelLength, upsampleFactor),
      ringBuffer = Float32List(
        _delayLineLengthFor(kernelLength, upsampleFactor) *
            firInterpolatorChannelCount,
      ),
      ringBufferPosition = 0,
      phase = upsampleFactor.toDouble();

  /// Filter coefficients (upstream `constants.taps`, a copy).
  final Float32List taps;

  /// Indicates whether to interpolate filter taps.
  final bool usePhaseInterpolation;

  /// Size of array of filter coefficients.
  final int numberOfTaps;

  /// Upsampling factor.
  final int numberOfPhases;

  /// Downsampling factor.
  final double phaseIncrement;

  /// Index of last delay line element, generally greater than
  /// [numberOfTaps] to form a proper binary mask.
  final int delayLineMask;

  /// Delay line, `delayLineMask + 1` stereo frames, zero-filled
  /// upstream (Float32List is zero-filled by construction).
  final Float32List ringBuffer;

  /// Index of current sample in delay line.
  int ringBufferPosition;

  /// Current phase.
  double phase;

  static int _delayLineLengthFor(int kernelLength, int upsampleFactor) {
    final minDelayLineLength = (kernelLength / upsampleFactor).ceil();
    var delayLineLength = 2;
    while (delayLineLength < minDelayLineLength) {
      delayLineLength <<= 1;
    }
    return delayLineLength;
  }

  static int _delayLineMaskFor(int kernelLength, int upsampleFactor) {
    return _delayLineLengthFor(kernelLength, upsampleFactor) - 1;
  }

  @override
  void process(FloatSampleCursor inSamples, FloatSampleCursor outSamples) {
    while (outSamples.length > 0) {
      while (needNextInSample()) {
        if (inSamples.length == 0) return;
        addInSamples(inSamples);
        inSamples.length--;
      }
      getOutSamplesStereo(outSamples);
      outSamples.length--;
    }
  }

  @override
  int estimateInLength(int outLength) {
    return ((outLength * phaseIncrement + phase) / numberOfPhases).toInt();
  }

  /// Upstream `needNextInSample`.
  bool needNextInSample() {
    return numberOfPhases <= phase;
  }

  /// Upstream `addInSamples`.
  void addInSamples(FloatSampleCursor inSamples) {
    ringBufferPosition = (ringBufferPosition - 1) & delayLineMask;
    for (var i = 0; i < firInterpolatorChannelCount; i++) {
      ringBuffer[ringBufferPosition * firInterpolatorChannelCount + i] =
          inSamples.samples[inSamples.position++];
    }
    phase -= numberOfPhases;
  }

  /// Upstream `getOutSamplesStereo`, optimised for processing
  /// stereo interleaved streams.
  void getOutSamplesStereo(FloatSampleCursor outSamples) {
    var leftSample = 0.0;
    var rightSample = 0.0;
    var delaySampleIx = ringBufferPosition;
    if (usePhaseInterpolation) {
      final phaseFraction = phase - phase.floorToDouble();
      final maxTapIx = phaseFraction == 0 ? numberOfTaps : numberOfTaps - 1;
      for (
        var tapIx = phase.toInt();
        tapIx < maxTapIx;
        tapIx += numberOfPhases
      ) {
        final tap =
            taps[tapIx] + (taps[tapIx + 1] - taps[tapIx]) * phaseFraction;
        leftSample +=
            tap * ringBuffer[delaySampleIx * firInterpolatorChannelCount];
        rightSample +=
            tap * ringBuffer[delaySampleIx * firInterpolatorChannelCount + 1];
        delaySampleIx = (delaySampleIx + 1) & delayLineMask;
      }
    } else {
      // Optimised for rational resampling ratios when phase is
      // always integer.
      for (
        var tapIx = phase.toInt();
        tapIx < numberOfTaps;
        tapIx += numberOfPhases
      ) {
        final tap = taps[tapIx];
        leftSample +=
            tap * ringBuffer[delaySampleIx * firInterpolatorChannelCount];
        rightSample +=
            tap * ringBuffer[delaySampleIx * firInterpolatorChannelCount + 1];
        delaySampleIx = (delaySampleIx + 1) & delayLineMask;
      }
    }
    outSamples.samples[outSamples.position++] = leftSample;
    outSamples.samples[outSamples.position++] = rightSample;
    phase += phaseIncrement;
  }
}

/// Port of upstream `SincResampler::Utils` (SincResampler.h/.cpp).
class SincResamplerUtils {
  /// Upstream `computeResampleFactors`, with the out-parameters
  /// returned as a record `(upsampleFactor, downsampleFactor)`.
  static (int upsampleFactor, double downsampleFactor) computeResampleFactors(
    double inputFrequency,
    double outputFrequency,
    int maxUpsampleFactor,
  ) {
    const double rationalRatioAccuracyFactor = 1E15;
    var upsampleFactor = outputFrequency.toInt();
    final downsampleFactorInt = inputFrequency.toInt();
    if (upsampleFactor == outputFrequency &&
        downsampleFactorInt == inputFrequency) {
      // Input and output frequencies are integers, try to reduce them
      final gcd = greatestCommonDivisor(upsampleFactor, downsampleFactorInt);
      double downsampleFactor;
      if (gcd > 1) {
        upsampleFactor ~/= gcd;
        downsampleFactor = downsampleFactorInt / gcd;
      } else {
        downsampleFactor = downsampleFactorInt.toDouble();
      }
      if (upsampleFactor <= maxUpsampleFactor) {
        return (upsampleFactor, downsampleFactor);
      }
    } else {
      // Try to recover rational resample ratio by brute force
      final inputToOutputRatio = inputFrequency / outputFrequency;
      for (var i = 1; i <= maxUpsampleFactor; ++i) {
        final testFactor = inputToOutputRatio * i;
        if ((rationalRatioAccuracyFactor * testFactor + 0.5).floorToDouble() ==
            rationalRatioAccuracyFactor * (testFactor + 0.5).floorToDouble()) {
          // inputToOutputRatio found to be rational within the accuracy
          upsampleFactor = i;
          final downsampleFactor = (testFactor + 0.5).floorToDouble();
          return (upsampleFactor, downsampleFactor);
        }
      }
    }
    // Use interpolation of FIR taps as the last resort
    upsampleFactor = maxUpsampleFactor;
    final downsampleFactor =
        maxUpsampleFactor * inputFrequency / outputFrequency;
    return (upsampleFactor, downsampleFactor);
  }

  /// Upstream `greatestCommonDivisor`.
  static int greatestCommonDivisor(int a, int b) {
    while (0 < b) {
      final r = a % b;
      a = b;
      b = r;
    }
    return a;
  }
}

/// Port of upstream `SincResampler::KaizerWindow` (sic; upstream
/// spelling) in SincResampler.h/.cpp.
class KaizerWindow {
  /// Upstream `estimateBeta`.
  static double estimateBeta(double dbRipple) {
    return 0.1102 * (dbRipple - 8.7);
  }

  /// Upstream `estimateOrder`.
  static int estimateOrder(double dbRipple, double fp, double fs) {
    const double mPi = 3.1415926535897932;
    final transBW = (fs - fp);
    return ((dbRipple - 8) / (2.285 * 2 * mPi * transBW)).ceil();
  }

  /// Upstream `bessel` (modified Bessel function I0 series).
  static double bessel(double x) {
    const double eps = 1.11E-16;
    var sum = 0.0;
    var f = 1.0;
    for (var i = 1; ; ++i) {
      f *= (0.5 * x / i);
      final f2 = f * f;
      if (f2 <= sum * eps) break;
      sum += f2;
    }
    return 1.0 + sum;
  }

  /// Upstream `windowedSinc`: fills [kernel] (length `order + 1`)
  /// symmetrically from the centre tap outward.
  static void windowedSinc(
    Float32List kernel,
    int order,
    double fc,
    double beta,
    double amp,
  ) {
    const double mPi = 3.1415926535897932;
    final fcPi = mPi * fc;
    final recipOrder = 1.0 / order;
    final mult = 2.0 * fc * amp / bessel(beta);
    for (var i = order, j = 0; 0 <= i; i -= 2, ++j) {
      final xw = i * recipOrder;
      final win = bessel(beta * math.sqrt((1.0 - xw * xw).abs()));
      final xs = i * fcPi;
      final sinc = (i == 0) ? 1.0 : math.sin(xs) / xs;
      final imp = mult * sinc * win;
      kernel[j] = imp;
      kernel[order - j] = imp;
    }
  }
}

/// Port of upstream `SincResampler` namespace factory
/// (SincResampler.h/.cpp) as a static-method holder class.
class SincResampler {
  /// Upstream `createSincResampler`: builds a windowed-sinc FIR
  /// stage for the given input/output/passband/stopband frequencies.
  static ResamplerStage createSincResampler(
    double inputFrequency,
    double outputFrequency,
    double passbandFrequency,
    double stopbandFrequency,
    double dbSNR,
    int maxUpsampleFactor,
  ) {
    final (
      upsampleFactor,
      downsampleFactor,
    ) = SincResamplerUtils.computeResampleFactors(
      inputFrequency,
      outputFrequency,
      maxUpsampleFactor,
    );
    final baseSamplePeriod = 1.0 / (inputFrequency * upsampleFactor);
    final fp = passbandFrequency * baseSamplePeriod;
    final fs = stopbandFrequency * baseSamplePeriod;
    final fc = 0.5 * (fp + fs);
    final beta = KaizerWindow.estimateBeta(dbSNR);
    final order = KaizerWindow.estimateOrder(dbSNR, fp, fs);
    final kernelLength = order + 1;
    final windowedSincKernel = Float32List(kernelLength);
    KaizerWindow.windowedSinc(
      windowedSincKernel,
      order,
      fc,
      beta,
      upsampleFactor.toDouble(),
    );
    return FIRResampler(
      upsampleFactor,
      downsampleFactor,
      windowedSincKernel,
      kernelLength,
    );
  }
}

/// Port of upstream `ResamplerModel::Quality` (ResamplerModel.h).
///
/// Upstream values are `FASTEST`, `FAST`, `GOOD`, `BEST`; the
/// codebase convention (see enumerations.dart) renames them to
/// lower camel case.
enum ResamplerModelQuality {
  /// Use when the speed is more important than the audio quality.
  fastest,

  /// Use FAST quality setting of the IIR stage (50% of passband
  /// retained).
  fast,

  /// Use GOOD quality setting of the IIR stage (77% of passband
  /// retained).
  good,

  /// Use BEST quality setting of the IIR stage (95% of passband
  /// retained).
  best,
}

/// Port of upstream `ResamplerModel` namespace (ResamplerModel.h/
/// .cpp) as a static-method holder class: a model consists of one
/// or more [ResamplerStage] instances connected in a cascade.
///
/// Dart has no overloads, so the three upstream
/// `createResamplerModel` overloads map to [createResamplerModel]
/// (source/target rates + quality), [createResamplerModelFromStages]
/// (stage list) and [createResamplerModelFromStage] (single stage).
class ResamplerModel {
  /// Upstream `DEFAULT_DB_SNR`: seems to be a good choice for
  /// 16-bit integer samples.
  static const double defaultDbSnr = 106;

  /// Upstream `DEFAULT_WINDOWED_SINC_MAX_DOWNSAMPLE_FACTOR`: when
  /// using linear interpolation, the oversampling factor necessary
  /// to achieve [defaultDbSnr] is about 256 (upper estimation from
  /// the linear interpolator frequency response).
  static const int defaultWindowedSincMaxDownsampleFactor = 256;

  /// Upstream `DEFAULT_WINDOWED_SINC_MAX_UPSAMPLE_FACTOR`: in the
  /// default resampler model the input to the windowed sinc filter
  /// is always at least 2x oversampled during upsampling, so an
  /// oversampling factor of 128 should suffice for [defaultDbSnr].
  static const int defaultWindowedSincMaxUpsampleFactor =
      defaultWindowedSincMaxDownsampleFactor ~/ 2;

  /// Upstream `CHANNEL_COUNT` / `MAX_SAMPLES_PER_RUN` file statics.
  static const int channelCount = 2;
  static const int maxSamplesPerRun = 4096;

  /// Port of upstream `createResamplerModel(source,
  /// sourceSampleRate, targetSampleRate, quality)`.
  static FloatSampleProvider createResamplerModel(
    FloatSampleProvider source,
    double sourceSampleRate,
    double targetSampleRate,
    ResamplerModelQuality quality,
  ) {
    if (sourceSampleRate == targetSampleRate) {
      return source;
    }
    if (quality == ResamplerModelQuality.fastest) {
      return _InternalResamplerCascadeStage(
        source,
        LinearResampler(sourceSampleRate, targetSampleRate),
      );
    }
    // Upstream static_casts ResamplerModel::Quality to
    // IIRResampler::Quality; FASTEST was handled above, so the
    // remaining values map by name.
    final iirQuality = switch (quality) {
      ResamplerModelQuality.fast => IIRQuality.fast,
      ResamplerModelQuality.good => IIRQuality.good,
      ResamplerModelQuality.best => IIRQuality.best,
      ResamplerModelQuality.fastest => IIRQuality.custom,
    };
    final iirPassbandFraction = IIRResampler.getPassbandFractionForQuality(
      iirQuality,
    );
    if (sourceSampleRate < targetSampleRate) {
      final iir2xInterpolator = IIR2xInterpolator(iirQuality);
      final iir2xInterpolatorStage = _InternalResamplerCascadeStage(
        source,
        iir2xInterpolator,
      );
      if (2.0 * sourceSampleRate == targetSampleRate) {
        return iir2xInterpolatorStage;
      }
      final passband = 0.5 * sourceSampleRate * iirPassbandFraction;
      final stopband = 1.5 * sourceSampleRate;
      final sincResampler = SincResampler.createSincResampler(
        2.0 * sourceSampleRate,
        targetSampleRate,
        passband,
        stopband,
        defaultDbSnr,
        defaultWindowedSincMaxUpsampleFactor,
      );
      return _InternalResamplerCascadeStage(
        iir2xInterpolatorStage,
        sincResampler,
      );
    }
    if (sourceSampleRate == 2.0 * targetSampleRate) {
      final iir2xDecimator = IIR2xDecimator(iirQuality);
      return _InternalResamplerCascadeStage(source, iir2xDecimator);
    }
    final passband = 0.5 * targetSampleRate * iirPassbandFraction;
    final stopband = 1.5 * targetSampleRate;
    final sincOutSampleRate = 2.0 * targetSampleRate;
    final maxUpsampleFactor =
        (defaultWindowedSincMaxDownsampleFactor *
                sincOutSampleRate /
                sourceSampleRate)
            .ceil();
    final sincResampler = SincResampler.createSincResampler(
      sourceSampleRate,
      sincOutSampleRate,
      passband,
      stopband,
      defaultDbSnr,
      maxUpsampleFactor,
    );
    final sincResamplerStage = _InternalResamplerCascadeStage(
      source,
      sincResampler,
    );
    final iir2xDecimator = IIR2xDecimator(iirQuality);
    return _InternalResamplerCascadeStage(sincResamplerStage, iir2xDecimator);
  }

  /// Port of upstream `createResamplerModel(source, stages,
  /// stageCount)`: wraps [source] in one cascade stage per entry
  /// of [stages], in order.
  static FloatSampleProvider createResamplerModelFromStages(
    FloatSampleProvider source,
    List<ResamplerStage> stages,
  ) {
    var prevStage = source;
    for (final stage in stages) {
      prevStage = _CascadeStage(prevStage, stage);
    }
    return prevStage;
  }

  /// Port of upstream `createResamplerModel(source, stage)`.
  static FloatSampleProvider createResamplerModelFromStage(
    FloatSampleProvider source,
    ResamplerStage stage,
  ) {
    return _CascadeStage(source, stage);
  }

  /// Port of upstream `freeResamplerModel`.
  ///
  /// No-op in Dart: there is no manual memory to free, and the
  /// cascade stages and their resampler stages become unreachable
  /// once the caller drops the model (upstream's
  /// `InternalResamplerCascadeStage` destructor deletes its stage;
  /// the GC reclaims both here). Kept for API parity with the
  /// upstream call sequence. [source] is unused, as the identity
  /// case in upstream also stops there.
  static void freeResamplerModel(
    FloatSampleProvider model,
    FloatSampleProvider source,
  ) {
    // No-op: garbage-collected in Dart (see doc comment).
  }
}

/// Port of upstream `CascadeStage` (ResamplerModel.cpp): pulls
/// input from [source] in chunks of at most
/// [ResamplerModel.maxSamplesPerRun] frames and runs it through
/// [resamplerStage] until the requested output is filled.
class _CascadeStage implements FloatSampleProvider {
  _CascadeStage(this.source, this.resamplerStage);

  /// Upstream `resamplerStage`.
  final ResamplerStage resamplerStage;

  /// Upstream `source`.
  final FloatSampleProvider source;

  /// Upstream `buffer` (preallocated once, reused every refill).
  final Float32List buffer = Float32List(
    ResamplerModel.channelCount * ResamplerModel.maxSamplesPerRun,
  );

  /// Reusable cursors (upstream `bufferPtr`/`size` plus the output
  /// pointer/length pair), reused across calls to avoid per-call
  /// allocation in steady state.
  final FloatSampleCursor _inCursor = FloatSampleCursor(Float32List(0), 0, 0);
  final FloatSampleCursor _outCursor = FloatSampleCursor(Float32List(0), 0, 0);

  @override
  void getOutputSamples(Float32List outBuffer, int length) {
    _outCursor.samples = outBuffer;
    _outCursor.position = 0;
    _outCursor.length = length;
    while (_outCursor.length > 0) {
      if (_inCursor.length == 0) {
        var size = resamplerStage.estimateInLength(_outCursor.length);
        if (size < 1) {
          size = 1;
        } else if (ResamplerModel.maxSamplesPerRun < size) {
          size = ResamplerModel.maxSamplesPerRun;
        }
        source.getOutputSamples(buffer, size);
        _inCursor.samples = buffer;
        _inCursor.position = 0;
        _inCursor.length = size;
      }
      resamplerStage.process(_inCursor, _outCursor);
    }
  }
}

/// Port of upstream `InternalResamplerCascadeStage`: a cascade
/// stage whose destructor deletes its resampler stage. The
/// destructor has no Dart counterpart (the stage is
/// garbage-collected with the model), so this is a marker subclass
/// documenting the ownership difference.
class _InternalResamplerCascadeStage extends _CascadeStage {
  _InternalResamplerCascadeStage(super.source, super.resamplerStage);
}
