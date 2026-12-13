// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2022 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of Analog.h and Analog.cpp from munt libmt32emu 2.8.4.
//
// Float semantics: upstream computes in C++ float (binary32); Dart
// computes in double (binary64) with no per-operation rounding, so
// float results may differ from upstream float in last bits and
// gates are tolerance-based. Float sample buffers are Float32List
// views treated as 0-based (callers pass sublistView), with samples
// in Int16 scale (-32768..32767) exactly as upstream FloatSample.
//
// The int (BIT16S) path reproduces the gain math inlined in
// synth.dart's DIGITAL_ONLY renderer: synth/reverb gains are clamped
// to 256.0, scaled by 256 and truncated (getIntOutputGain), the
// reverb gain is scaled by 0.68 outside MT-32 compatibility mode,
// samples are mixed in IntSampleEx and shifted right by 8
// (normaliseSample), then clipped.

import 'dart:typed_data';

import 'enumerations.dart';

/// Port of upstream `Analog` (Analog.h). All sample lists are
/// 0-based views: callers pass sublist views starting at the first
/// frame to process. [processInt] / [processFloat] write interleaved
/// stereo into the output list. A null output list means upstream
/// NULL: internal LPF positions advance by `outLength` and nothing
/// is written (input lists are not read).
abstract class Analog {
  /// Port of `Analog::createAnalog`.
  factory Analog.create(
    AnalogOutputMode mode,
    bool oldMT32AnalogLPF,
    RendererType rendererType,
  ) {
    switch (rendererType) {
      case RendererType.bit16s:
        return _AnalogImplInt(mode, oldMT32AnalogLPF);
      case RendererType.float:
        return _AnalogImplFloat(mode, oldMT32AnalogLPF);
    }
  }

  int getOutputSampleRate();

  int getDACStreamsLength(int outputLength);

  void setSynthOutputGain(double gain);

  void setReverbOutputGain(double gain, bool mt32ReverbCompatibilityMode);

  bool processInt(
    Int16List? outStream,
    Int16List? nonReverbLeft,
    Int16List? nonReverbRight,
    Int16List? reverbDryLeft,
    Int16List? reverbDryRight,
    Int16List? reverbWetLeft,
    Int16List? reverbWetRight,
    int outLength,
  );

  bool processFloat(
    Float32List? outStream,
    Float32List? nonReverbLeft,
    Float32List? nonReverbRight,
    Float32List? reverbDryLeft,
    Float32List? reverbDryRight,
    Float32List? reverbWetLeft,
    Float32List? reverbWetRight,
    int outLength,
  );
}

// FIR approximation taps for CoarseLowPassFilter, Analog.cpp lines
// 35-54. Float taps are upstream FloatSample values held in double.
const List<double> coarseLpfFloatTapsMt32 = [
  1.272473681,
  -0.220267785,
  -0.158039905,
  0.179603785,
  -0.111484097,
  0.054137498,
  -0.023518029,
  0.010997169,
  -0.006935698,
];

const List<double> coarseLpfFloatTapsCm32l = [
  1.340615635,
  -0.403331694,
  0.036005517,
  0.066156844,
  -0.069672532,
  0.049563806,
  -0.031113416,
  0.019169774,
  -0.012421368,
];

const int coarseLpfIntFractionBits = 14; // COARSE_LPF_INT_FRACTION_BITS

const List<int> coarseLpfIntTapsMt32 = [
  20848,
  -3609,
  -2589,
  2943,
  -1827,
  887,
  -385,
  180,
  -114,
];

const List<int> coarseLpfIntTapsCm32l = [
  21965,
  -6608,
  590,
  1084,
  -1142,
  812,
  -510,
  314,
  -204,
];

// AccurateLowPassFilter taps, Analog.cpp lines 67-86 (49 taps each:
// ACCURATE_LPF_DELAY_LINE_LENGTH * ACCURATE_LPF_NUMBER_OF_PHASES + 1).
const List<double> accurateLpfTapsMt32 = [
  0.003429281,
  0.025929869,
  0.096587777,
  0.228884848,
  0.372413431,
  0.412386503,
  0.263980018,
  -0.014504962,
  -0.237394528,
  -0.257043496,
  -0.103436603,
  0.063996095,
  0.124562333,
  0.083703206,
  0.013921662,
  -0.033475018,
  -0.046239712,
  -0.029310921,
  0.00126585,
  0.021060961,
  0.017925605,
  0.003559874,
  -0.005105248,
  -0.005647917,
  -0.004157918,
  -0.002065664,
  0.00158747,
  0.003762585,
  0.001867137,
  -0.001090028,
  -0.001433979,
  -0.00022367,
  4.34308e-05,
  -0.000247827,
  0.000157087,
  0.000605823,
  0.000197317,
  -0.000370511,
  -0.000261202,
  9.96069e-05,
  9.85073e-05,
  -5.28754e-05,
  -1.00912e-05,
  7.69943e-05,
  2.03162e-05,
  -5.67967e-05,
  -3.30637e-05,
  1.61958e-05,
  1.73041e-05,
];

const List<double> accurateLpfTapsCm32l = [
  0.003917452,
  0.030693861,
  0.116424199,
  0.275101674,
  0.43217361,
  0.431247894,
  0.183255659,
  -0.174955671,
  -0.354240244,
  -0.212401714,
  0.072259178,
  0.204655344,
  0.108336211,
  -0.039099027,
  -0.075138174,
  -0.026261906,
  0.00582663,
  0.003052193,
  0.00613657,
  0.017017951,
  0.008732535,
  -0.011027427,
  -0.012933664,
  0.001158097,
  0.006765958,
  0.00046778,
  -0.002191106,
  0.001561017,
  0.001842871,
  -0.001996876,
  -0.002315836,
  0.000980965,
  0.001817454,
  -0.000243272,
  -0.000972848,
  0.000149941,
  0.000498886,
  -0.000204436,
  -0.000347415,
  0.000142386,
  0.000249137,
  -4.32946e-05,
  -0.000131231,
  3.88575e-07,
  4.48813e-05,
  -1.31906e-06,
  -1.03499e-05,
  7.71971e-06,
  2.86721e-06,
];

/// CM-32L reverb-to-LA32 analog output gain factor (Analog.cpp:91).
const double cm32lReverbToLa32AnalogOutputGainFactor = 0.68;

const int outputGainFractionBits = 8; // OUTPUT_GAIN_FRACTION_BITS
const double outputGainMultiplier = 256.0; // float(1 << 8)

const int coarseLpfDelayLineLength = 8;
const int accurateLpfDelayLineLength = 16;
const int accurateLpfNumberOfPhases = 3;
const int accurateLpfPhaseIncrementRegular = 2;
const int accurateLpfPhaseIncrementOversampled = 1;

// Analog.cpp lines 101-102.
const List<List<int>> accurateLpfDeltasRegular = [
  [0, 0, 0],
  [1, 1, 0],
  [1, 2, 1],
];
const List<List<int>> accurateLpfDeltasOversampled = [
  [0, 0, 0],
  [1, 0, 0],
  [1, 0, 1],
];

// Port of Synth::clipSampleEx(Bit32s) (Synth.h:275-281): clamp to
// [-32768, 32767]. Dart int is 64-bit; upstream's Bit32s input is
// truncated to 32 bits first so the >> 31 sign test matches (as in
// synth.dart's clipSampleEx).
int _clipSampleExInt(int sampleEx) {
  final s = sampleEx.toSigned(32);
  return ((-0x8000 <= s) && (s <= 0x7FFF)) ? s : ((s >> 31) ^ 0x7FFF);
}

// Port of Synth::clipSampleEx(float) (Synth.h:283-285): identity.
double _clipSampleExFloat(double sampleEx) => sampleEx;

// Analog.cpp:190-196 normaliseSample specializations.
int _normaliseInt(int sample) => sample >> outputGainFractionBits;
double _normaliseFloat(double sample) => sample;

// Analog.cpp:198-204.
double _getActualReverbOutputGain(double reverbGain, bool compatMode) =>
    compatMode
    ? reverbGain
    : reverbGain * cm32lReverbToLa32AnalogOutputGainFactor;

int _getIntOutputGain(double outputGain) {
  final g = outputGainMultiplier < outputGain
      ? outputGainMultiplier
      : outputGain;
  return (g * outputGainMultiplier).toInt();
}

/// Integer LPF interface: upstream `AbstractLowPassFilter<IntSampleEx>`.
abstract class AbstractLowPassFilterInt {
  int processInt(int sample);
  bool hasNextSample() => false;
  int getOutputSampleRate() => mt32emuSampleRate;
  int estimateInSampleCount(int outSamples) => outSamples;
  void addPositionIncrement(int positionIncrement) {}
}

/// Float LPF interface: upstream `AbstractLowPassFilter<FloatSample>`.
abstract class AbstractLowPassFilterFloat {
  double processFloat(double sample);
  bool hasNextSample() => false;
  int getOutputSampleRate() => mt32emuSampleRate;
  int estimateInSampleCount(int outSamples) => outSamples;
  void addPositionIncrement(int positionIncrement) {}
}

/// Port of upstream `NullLowPassFilter` (Analog.cpp:128-133):
/// identity for both sample types (digitalOnly output mode).
class NullLowPassFilter
    implements AbstractLowPassFilterInt, AbstractLowPassFilterFloat {
  @override
  int processInt(int sample) => sample;

  @override
  double processFloat(double sample) => sample;

  @override
  bool hasNextSample() => false;

  @override
  int getOutputSampleRate() => mt32emuSampleRate;

  @override
  int estimateInSampleCount(int outSamples) => outSamples;

  @override
  void addPositionIncrement(int positionIncrement) {}
}

/// Port of upstream `CoarseLowPassFilter<IntSampleEx>`
/// (integer taps, Analog.cpp:136-167, 353-355, 363-365).
class CoarseLowPassFilterInt implements AbstractLowPassFilterInt {
  CoarseLowPassFilterInt(bool oldMT32AnalogLPF)
    : _lpfTaps = oldMT32AnalogLPF
          ? coarseLpfIntTapsMt32
          : coarseLpfIntTapsCm32l;

  final List<int> _lpfTaps;
  final Int32List _ringBuffer = Int32List(coarseLpfDelayLineLength);
  int _ringBufferPosition = 0;

  @override
  int processInt(int inSample) {
    const mask = coarseLpfDelayLineLength - 1;
    var sample =
        _lpfTaps[coarseLpfDelayLineLength] * _ringBuffer[_ringBufferPosition];
    _ringBuffer[_ringBufferPosition] = _clipSampleExInt(inSample);
    for (var i = 0; i < coarseLpfDelayLineLength; i++) {
      sample += _lpfTaps[i] * _ringBuffer[(i + _ringBufferPosition) & mask];
    }
    _ringBufferPosition = (_ringBufferPosition - 1) & mask;
    return sample >> coarseLpfIntFractionBits;
  }

  @override
  bool hasNextSample() => false;

  @override
  int getOutputSampleRate() => mt32emuSampleRate;

  @override
  int estimateInSampleCount(int outSamples) => outSamples;

  @override
  void addPositionIncrement(int positionIncrement) {}
}

/// Port of upstream `CoarseLowPassFilter<FloatSample>`
/// (float taps, Analog.cpp:136-167, 358-360, 368-370).
class CoarseLowPassFilterFloat implements AbstractLowPassFilterFloat {
  CoarseLowPassFilterFloat(bool oldMT32AnalogLPF)
    : _lpfTaps = oldMT32AnalogLPF
          ? coarseLpfFloatTapsMt32
          : coarseLpfFloatTapsCm32l;

  final List<double> _lpfTaps;
  final Float64List _ringBuffer = Float64List(coarseLpfDelayLineLength);
  int _ringBufferPosition = 0;

  @override
  double processFloat(double inSample) {
    const mask = coarseLpfDelayLineLength - 1;
    var sample =
        _lpfTaps[coarseLpfDelayLineLength] * _ringBuffer[_ringBufferPosition];
    _ringBuffer[_ringBufferPosition] = _clipSampleExFloat(inSample);
    for (var i = 0; i < coarseLpfDelayLineLength; i++) {
      sample += _lpfTaps[i] * _ringBuffer[(i + _ringBufferPosition) & mask];
    }
    _ringBufferPosition = (_ringBufferPosition - 1) & mask;
    return sample;
  }

  @override
  bool hasNextSample() => false;

  @override
  int getOutputSampleRate() => mt32emuSampleRate;

  @override
  int estimateInSampleCount(int outSamples) => outSamples;

  @override
  void addPositionIncrement(int positionIncrement) {}
}

/// Port of upstream `AccurateLowPassFilter` (Analog.cpp:169-188,
/// 372-424): polyphase FIR shared by the int and float renderers.
/// The int overload truncates the float result (upstream
/// `IntSampleEx(FloatSample(sample))` cast).
class AccurateLowPassFilter
    implements AbstractLowPassFilterInt, AbstractLowPassFilterFloat {
  AccurateLowPassFilter(bool oldMT32AnalogLPF, bool oversample)
    : _lpfTaps = oldMT32AnalogLPF ? accurateLpfTapsMt32 : accurateLpfTapsCm32l,
      _deltas = oversample
          ? accurateLpfDeltasOversampled
          : accurateLpfDeltasRegular,
      _phaseIncrement = oversample
          ? accurateLpfPhaseIncrementOversampled
          : accurateLpfPhaseIncrementRegular,
      _outputSampleRate =
          mt32emuSampleRate *
          accurateLpfNumberOfPhases ~/
          (oversample
              ? accurateLpfPhaseIncrementOversampled
              : accurateLpfPhaseIncrementRegular);

  final List<double> _lpfTaps;
  final List<List<int>> _deltas;
  final int _phaseIncrement;
  final int _outputSampleRate;
  final Float64List _ringBuffer = Float64List(accurateLpfDelayLineLength);
  int _ringBufferPosition = 0;
  int _phase = 0;

  @override
  double processFloat(double inSample) {
    const mask = accurateLpfDelayLineLength - 1;
    var sample = _phase == 0
        ? _lpfTaps[accurateLpfDelayLineLength * accurateLpfNumberOfPhases] *
              _ringBuffer[_ringBufferPosition]
        : 0.0;
    if (!hasNextSample()) {
      _ringBuffer[_ringBufferPosition] = inSample;
    }
    var tapIx = _phase;
    for (
      var delaySampleIx = 0;
      delaySampleIx < accurateLpfDelayLineLength;
      delaySampleIx++, tapIx += accurateLpfNumberOfPhases
    ) {
      sample +=
          _lpfTaps[tapIx] *
          _ringBuffer[(delaySampleIx + _ringBufferPosition) & mask];
    }
    _phase += _phaseIncrement;
    if (accurateLpfNumberOfPhases <= _phase) {
      _phase -= accurateLpfNumberOfPhases;
      _ringBufferPosition = (_ringBufferPosition - 1) & mask;
    }
    return accurateLpfNumberOfPhases * sample;
  }

  @override
  int processInt(int sample) => processFloat(sample.toDouble()).toInt();

  @override
  bool hasNextSample() => _phaseIncrement <= _phase;

  @override
  int getOutputSampleRate() => _outputSampleRate;

  @override
  int estimateInSampleCount(int outSamples) {
    final cycleCount = outSamples ~/ accurateLpfNumberOfPhases;
    final remainder = outSamples - cycleCount * accurateLpfNumberOfPhases;
    return cycleCount * _phaseIncrement + _deltas[remainder][_phase];
  }

  @override
  void addPositionIncrement(int positionIncrement) {
    _phase =
        (_phase + positionIncrement * _phaseIncrement) %
        accurateLpfNumberOfPhases;
  }
}

AbstractLowPassFilterInt _createIntLpf(AnalogOutputMode mode, bool oldLpf) {
  switch (mode) {
    case AnalogOutputMode.coarse:
      return CoarseLowPassFilterInt(oldLpf);
    case AnalogOutputMode.accurate:
      return AccurateLowPassFilter(oldLpf, false);
    case AnalogOutputMode.oversampled:
      return AccurateLowPassFilter(oldLpf, true);
    case AnalogOutputMode.digitalOnly:
      return NullLowPassFilter();
  }
}

AbstractLowPassFilterFloat _createFloatLpf(AnalogOutputMode mode, bool oldLpf) {
  switch (mode) {
    case AnalogOutputMode.coarse:
      return CoarseLowPassFilterFloat(oldLpf);
    case AnalogOutputMode.accurate:
      return AccurateLowPassFilter(oldLpf, false);
    case AnalogOutputMode.oversampled:
      return AccurateLowPassFilter(oldLpf, true);
    case AnalogOutputMode.digitalOnly:
      return NullLowPassFilter();
  }
}

/// Port of upstream `AnalogImpl<IntSampleEx>` (Analog.cpp:207-266,
/// 283-285, 293-296, 304-312, 324-336). Null input lists (with a
/// non-null output) read as zero; upstream dereferences its raw
/// pointers unconditionally.
class _AnalogImplInt implements Analog {
  _AnalogImplInt(AnalogOutputMode mode, bool oldMT32AnalogLPF)
    : _left = _createIntLpf(mode, oldMT32AnalogLPF),
      _right = _createIntLpf(mode, oldMT32AnalogLPF);

  final AbstractLowPassFilterInt _left;
  final AbstractLowPassFilterInt _right;
  int _synthGain = 0;
  int _reverbGain = 0;

  @override
  int getOutputSampleRate() => _left.getOutputSampleRate();

  @override
  int getDACStreamsLength(int outputLength) =>
      _left.estimateInSampleCount(outputLength);

  @override
  void setSynthOutputGain(double gain) {
    _synthGain = _getIntOutputGain(gain);
  }

  @override
  void setReverbOutputGain(double gain, bool mt32ReverbCompatibilityMode) {
    _reverbGain = _getIntOutputGain(
      _getActualReverbOutputGain(gain, mt32ReverbCompatibilityMode),
    );
  }

  @override
  bool processInt(
    Int16List? outStream,
    Int16List? nonReverbLeft,
    Int16List? nonReverbRight,
    Int16List? reverbDryLeft,
    Int16List? reverbDryRight,
    Int16List? reverbWetLeft,
    Int16List? reverbWetRight,
    int outLength,
  ) {
    if (outStream == null) {
      _left.addPositionIncrement(outLength);
      _right.addPositionIncrement(outLength);
      return true;
    }
    var inIx = 0;
    var outIx = 0;
    var remaining = outLength;
    while (0 < remaining--) {
      final int outL;
      final int outR;
      if (_left.hasNextSample()) {
        outL = _left.processInt(0);
        outR = _right.processInt(0);
      } else {
        final inL = _normaliseInt(
          ((nonReverbLeft?[inIx] ?? 0) + (reverbDryLeft?[inIx] ?? 0)) *
                  _synthGain +
              (reverbWetLeft?[inIx] ?? 0) * _reverbGain,
        );
        final inR = _normaliseInt(
          ((nonReverbRight?[inIx] ?? 0) + (reverbDryRight?[inIx] ?? 0)) *
                  _synthGain +
              (reverbWetRight?[inIx] ?? 0) * _reverbGain,
        );
        inIx++;
        outL = _left.processInt(inL);
        outR = _right.processInt(inR);
      }
      outStream[outIx++] = _clipSampleExInt(outL);
      outStream[outIx++] = _clipSampleExInt(outR);
    }
    return true;
  }

  @override
  bool processFloat(
    Float32List? outStream,
    Float32List? nonReverbLeft,
    Float32List? nonReverbRight,
    Float32List? reverbDryLeft,
    Float32List? reverbDryRight,
    Float32List? reverbWetLeft,
    Float32List? reverbWetRight,
    int outLength,
  ) => false;
}

/// Port of upstream `AnalogImpl<FloatSample>` (Analog.cpp:207-266,
/// 289-291, 299-302, 315-322, 339-350). Null input lists (with a
/// non-null output) read as zero; upstream dereferences its raw
/// pointers unconditionally.
class _AnalogImplFloat implements Analog {
  _AnalogImplFloat(AnalogOutputMode mode, bool oldMT32AnalogLPF)
    : _left = _createFloatLpf(mode, oldMT32AnalogLPF),
      _right = _createFloatLpf(mode, oldMT32AnalogLPF);

  final AbstractLowPassFilterFloat _left;
  final AbstractLowPassFilterFloat _right;
  double _synthGain = 0;
  double _reverbGain = 0;

  @override
  int getOutputSampleRate() => _left.getOutputSampleRate();

  @override
  int getDACStreamsLength(int outputLength) =>
      _left.estimateInSampleCount(outputLength);

  @override
  void setSynthOutputGain(double gain) {
    _synthGain = gain;
  }

  @override
  void setReverbOutputGain(double gain, bool mt32ReverbCompatibilityMode) {
    _reverbGain = _getActualReverbOutputGain(gain, mt32ReverbCompatibilityMode);
  }

  @override
  bool processFloat(
    Float32List? outStream,
    Float32List? nonReverbLeft,
    Float32List? nonReverbRight,
    Float32List? reverbDryLeft,
    Float32List? reverbDryRight,
    Float32List? reverbWetLeft,
    Float32List? reverbWetRight,
    int outLength,
  ) {
    if (outStream == null) {
      _left.addPositionIncrement(outLength);
      _right.addPositionIncrement(outLength);
      return true;
    }
    var inIx = 0;
    var outIx = 0;
    var remaining = outLength;
    while (0 < remaining--) {
      final double outL;
      final double outR;
      if (_left.hasNextSample()) {
        outL = _left.processFloat(0);
        outR = _right.processFloat(0);
      } else {
        final inL = _normaliseFloat(
          ((nonReverbLeft?[inIx] ?? 0) + (reverbDryLeft?[inIx] ?? 0)) *
                  _synthGain +
              (reverbWetLeft?[inIx] ?? 0) * _reverbGain,
        );
        final inR = _normaliseFloat(
          ((nonReverbRight?[inIx] ?? 0) + (reverbDryRight?[inIx] ?? 0)) *
                  _synthGain +
              (reverbWetRight?[inIx] ?? 0) * _reverbGain,
        );
        inIx++;
        outL = _left.processFloat(inL);
        outR = _right.processFloat(inR);
      }
      outStream[outIx++] = _clipSampleExFloat(outL);
      outStream[outIx++] = _clipSampleExFloat(outR);
    }
    return true;
  }

  @override
  bool processInt(
    Int16List? outStream,
    Int16List? nonReverbLeft,
    Int16List? nonReverbRight,
    Int16List? reverbDryLeft,
    Int16List? reverbDryRight,
    Int16List? reverbWetLeft,
    Int16List? reverbWetRight,
    int outLength,
  ) => false;
}
