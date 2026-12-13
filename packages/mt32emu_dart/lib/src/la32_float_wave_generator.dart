// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2026 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of LA32FloatWaveGenerator.h / LA32FloatWaveGenerator.cpp
// and the LA32FloatMath.h helpers they use, from munt libmt32emu 2.8.4.
//
// Float semantics: upstream computes in C++ float (binary32); Dart
// computes in double (binary64). There is deliberately no per-operation
// rounding to binary32 here, so results may differ from upstream float
// in the last bits; gates against upstream output are tolerance-based.
//
// Math implementation choice: upstream defaults to
// MT32EMU_FASTER_MATH=1, i.e. FasterMath<LinearInterpolator, 12, 12>
// (12-bit exp2 and sine tables with linear interpolation) instead of
// VanillaMath. That is the variant ported here; its helpers appear as
// private top-level functions backed by two preallocated tables built
// once (lazily, and eagerly from initTables like upstream init()).
// The VanillaMath and quadratic-interpolation variants upstream are
// not ported.

import 'dart:math' as math;
import 'dart:typed_data';

import 'la32_wave_generator.dart';
import 'mmath.dart';
import 'tables.dart';

const double _middleCutoffValue = 128.0;
const double _resonanceDecayThresholdCutoffValue = 144.0;
const double _sampleRate = 32000.0; // SAMPLE_RATE upstream.

// LA32FloatMath::FasterMath<LinearInterpolator, 12, 12> tables.
// _exp2Table has SIZE_M1 + 1 entries (the extra entry holds 2^1 = 2
// to simplify rounding in _interpolateExp2).
const int _exp2SizeM1 = 1 << 12;
const int _sineSize = 1 << 12;

final Float64List _exp2Table = _buildExp2Table();
final double _exp2ScaleFactor = floatLn2 / _exp2SizeM1;
final Float64List _sineTable = _buildSineTable();
final double _sineScaleFactor = float2Pi / _sineSize;

// Accessed on every resonant sample; bound by
// LA32FloatPartialPair.initTables (upstream namespace-scope static
// pointer `resAmpDecayFactors`).
late Uint8List _resAmpDecayFactors;

Float64List _buildExp2Table() {
  final table = Float64List(_exp2SizeM1 + 1);
  final tableSizeRcp = 1.0 / _exp2SizeM1;
  for (var i = 0; i < _exp2SizeM1; i++) {
    table[i] = exp2f(tableSizeRcp * i);
  }
  table[_exp2SizeM1] = 2.0;
  return table;
}

Float64List _buildSineTable() {
  final table = Float64List(_sineSize);
  final scaleFactor = float2Pi / _sineSize;
  for (var i = 0; i < _sineSize; i++) {
    table[i] = math.sin(scaleFactor * i);
  }
  return table;
}

// LinearInterpolator::exp2Taylor.
double _interpolateExp2(double scaledFracX) {
  final tableIx = (scaledFracX + 0.5).toInt();
  final delta = (scaledFracX - tableIx) * _exp2ScaleFactor;
  final approxExp2 = _exp2Table[tableIx];
  return approxExp2 + approxExp2 * delta;
}

// Exp2Table::fexp2. Upstream preconditions: x is never negative and
// never exceeds 30.0 (call sites shake the formulae to ensure this).
double _fexp2(double x) {
  final upScale = x.toInt();
  final fracX = x - upScale;
  return _interpolateExp2(fracX * _exp2SizeM1) * (1 << upScale);
}

// Exp2Table::fexp2i with INDEX_BITS == FRAC_BITS == 12, so the
// mantissa is a direct table lookup (no interpolation) upstream.
// [x] is in the LA32 native fixed-point logarithmic format (12-bit
// fractional part) and must not exceed 16 * 4096.
double _fexp2i(int x) {
  final upScale = x >> 12;
  final fracX = x & 4095;
  return _exp2Table[fracX] * (1 << upScale);
}

// SineTable::fsin. [x] is scaled by PI (frequency relative to the
// Nyquist frequency) and must never be negative; call sites keep it
// within one sine period.
double _fsin(double x) {
  const piIx = _sineSize >> 1;
  const halfPiIx = _sineSize >> 2;
  final scaledX = x * piIx;
  final sinIx = (scaledX + 0.5).toInt();
  final approxSin = _sineTable[sinIx & (_sineSize - 1)];
  final cosIx = sinIx + halfPiIx;
  final approxCos = _sineTable[cosIx & (_sineSize - 1)];
  final delta = (scaledX - sinIx) * _sineScaleFactor;
  // LinearInterpolator::sinTaylor.
  return approxSin + approxCos * delta;
}

double _fcos(double x) => _fsin(x + 0.5);

double _cosineLengthFactor(double cutoff) {
  const mult = 1.0 / 256.0; // EXP2F(-MIDDLE_CUTOFF_VALUE / 16.0f)
  return _fexp2((2.0 * _middleCutoffValue - cutoff) / 16.0) * mult;
}

double _unlogPCMSample(int pcmSample) {
  const mult = 1.51609812e-5; // EXP2F(-32787.0f / 2048.0f)
  return _fexp2i(pcmSample << 1) * mult;
}

double _resonanceAmpBase(int resonance) {
  const mult = 1.0 / 128.0; // EXP2F(1.0f - 32.0f / 4.0f)
  return _fexp2i(resonance << 10) * mult;
}

double _pulseLengthFactor(int pulseWidth) {
  const mult = 0.125; // EXP2F(-192.0f / 64.0f)
  return _fexp2i((256 - pulseWidth) << 6) * mult;
}

double _linearAmpFactor(int amp) {
  const logAmpScaleFactor = 1.0 / 1024.0 / 4096.0;
  const mult = 1.5238139e-5; // EXP2F(-67117056.0f * logAmpScaleFactor)
  // TODO upstream: the amp value subtraction reverts what we did in
  // Partial::getAmpValue. Valid amps (from getAmpValue) keep
  // 67117056 - amp non-negative, as _fexp2 requires.
  return _fexp2((67117056 - amp) * logAmpScaleFactor) * mult;
}

double _frequency(int pitch) {
  const mult = _sampleRate / 65536.0; // SAMPLE_RATE * EXP2F(-16.0f)
  return _fexp2i(pitch) * mult;
}

double _attenuationFactorBelowMiddleCutoff(double cutoff) {
  const mult = 1.0 / 65536.0; // EXP2F(-0.125f * MIDDLE_CUTOFF_VALUE)
  return _fexp2(0.125 * cutoff) * mult;
}

double _unlogResonanceAmpFade(double resAmpFadeLog2) {
  const mult = 1.0 / (1 << 30);
  // Basically, the resonance wave barely affects the resulting wave
  // as soon as the log2 factor falls below -23 while working with
  // the IEEE floats. Picking -30 as the minimum log2 gives a bit
  // smoother transition yet ensures the argument fits _fexp2.
  return resAmpFadeLog2 < -30.0 ? 0.0 : _fexp2(30.0 + resAmpFadeLog2) * mult;
}

/// LA32FloatWaveGenerator is aimed to represent the exact model of
/// LA32 wave generator. The output square wave is created by adding
/// high / low linear segments in-between the rising and falling
/// cosine segments. Basically, it's very similar to the phase
/// distortion synthesis. Behaviour of a true resonance filter is
/// emulated by adding decaying sine wave. The beginning and the
/// ending of the resonant sine is multiplied by a cosine window.
/// To synthesise sawtooth waves, the resulting square wave is
/// multiplied by synchronous cosine wave.
class LA32FloatWaveGenerator {
  //***************************************************************************
  //  The local copy of partial parameters below
  //***************************************************************************

  bool active = false;

  // True means the resulting square wave is to be multiplied by the
  // synchronous cosine.
  bool sawtoothWaveform = false;

  // Values in range [1..31]; value 1 corresponds to the minimum
  // resonance.
  int resonance = 0; // Bit8u upstream.

  // Processed value in range [0..255]. Values in range [0..128] have
  // no effect and the resulting wave remains symmetrical; value 255
  // corresponds to the maximum possible asymmetry of the resulting
  // wave.
  int pulseWidth = 0; // Bit8u upstream.

  // Logarithmic PCM sample start address. Upstream is a
  // `const Bit16s*`; here the buffer plus an element offset into it.
  // Null means synth mode (upstream NULL check in isPCMWave()).
  Int16List? pcmWaveAddress;
  int pcmWaveOffset = 0;

  // Logarithmic PCM sample length.
  int pcmWaveLength = 0; // Bit32u upstream.

  // True for looped logarithmic PCM samples.
  bool pcmWaveLooped = false;

  // False for slave PCM partials in the structures with ring
  // modulation.
  bool pcmWaveInterpolated = false;

  //***************************************************************************
  // Internal variables below
  //***************************************************************************

  double wavePos = 0.0;
  double pcmPosition = 0.0;
  double pcmPositionDelta = 0.0;

  double resAmpBase = 0.0;
  double resAmp = 0.0;

  double ampFactor = 0.0;
  double freq = 0.0;

  // Scaled cutoff value to simplify calculations.
  double cutoff = 0.0;

  // Wave length in samples.
  double waveLen = 0.0;
  // Cosine segment length in samples.
  double cosineLen = 0.0;
  // Ratio of positive segment to wave length.
  double pulseLenFactor = 0.0;

  // For cutoff below 50, samples get attenuated exponentially, found
  // by sample analysis.
  double lowCutoffAttenuationFactor = 0.0;

  //***************************************************************************
  // Internal methods below
  //***************************************************************************

  void _updateWaveFormParameters() {
    cosineLen = 0.5 * waveLen;
    if (cutoff > _middleCutoffValue) {
      cosineLen *= _cosineLengthFactor(cutoff);
    }
  }

  double _getPCMSample(int position) {
    if (position >= pcmWaveLength) {
      if (!pcmWaveLooped) {
        return 0.0;
      }
      position = position % pcmWaveLength;
    }
    final pcmSample = pcmWaveAddress![pcmWaveOffset + position];
    final sampleValue = _unlogPCMSample(pcmSample & 32767);
    return (pcmSample & 32768) == 0 ? sampleValue : -sampleValue;
  }

  //***************************************************************************
  // Public methods below
  //***************************************************************************

  /// Initialise the WG engine for generation of synth partial
  /// samples and set up the invariant parameters.
  void initSynth(bool sawtoothWaveform, int pulseWidth, int resonance) {
    this.sawtoothWaveform = sawtoothWaveform;
    this.pulseWidth = pulseWidth & 0xFF; // Bit8u parameter upstream.
    this.resonance = resonance & 0xFF; // Bit8u parameter upstream.

    resAmpBase = _resonanceAmpBase(this.resonance);
    resAmp = resAmpBase;

    pulseLenFactor = this.pulseWidth > 128
        ? _pulseLengthFactor(this.pulseWidth)
        : 0.5;

    cutoff = 0.0;
    freq = 0.0;
    waveLen = 0.0;
    wavePos = 0.0;

    pcmWaveAddress = null;
    pcmWaveOffset = 0;
    active = true;
  }

  /// Initialise the WG engine for generation of PCM partial samples
  /// and set up the invariant parameters. [pcmData] plays the
  /// upstream `const Bit16s* pcmWaveAddress`; [pcmOffset] is the
  /// element offset of the wave start inside it.
  void initPCM(
    Int16List pcmData,
    int pcmOffset,
    int pcmWaveLength,
    bool pcmWaveLooped,
    bool pcmWaveInterpolated,
  ) {
    pcmWaveAddress = pcmData;
    pcmWaveOffset = pcmOffset;
    this.pcmWaveLength = pcmWaveLength & 0xFFFFFFFF; // Bit32u upstream.
    this.pcmWaveLooped = pcmWaveLooped;
    this.pcmWaveInterpolated = pcmWaveInterpolated;

    pcmPosition = 0.0;
    active = true;
  }

  /// Logarithmic amp of the wave generator. [amp] is Bit32u upstream.
  void setAmp(int amp) {
    ampFactor = _linearAmpFactor(amp & 0xFFFFFFFF);
  }

  /// Logarithmic frequency of the resulting wave. [pitch] is Bit16u.
  void setPitch(int pitch) {
    final lastFreq = freq;
    freq = _frequency(pitch & 0xFFFF); // Bit16u parameter upstream.

    if (isPCMWave()) {
      pcmPositionDelta = freq * 2048.0 / _sampleRate;
    } else {
      waveLen = _sampleRate / freq;
      wavePos *= lastFreq / freq;
      _updateWaveFormParameters();
    }
  }

  /// Composed of the base cutoff in range [78..178] left-shifted by
  /// 18 bits and the TVF modifier. [cutoff] is Bit32u upstream.
  void setCutoff(int cutoffVal) {
    cutoff = (cutoffVal & 0xFFFFFFFF) / 262144.0;

    // Correct resAmp for cutoff in range 50..66.
    if (cutoff >= _middleCutoffValue &&
        cutoff < _resonanceDecayThresholdCutoffValue) {
      resAmp = resAmpBase * _fsin((cutoff - _middleCutoffValue) / 32.0);
    } else {
      resAmp = resAmpBase;
    }
    lowCutoffAttenuationFactor = cutoff < _middleCutoffValue
        ? _attenuationFactorBelowMiddleCutoff(cutoff)
        : 1.0;
    _updateWaveFormParameters();
  }

  /// Generate the next sample using the current WG parameters.
  double generateNextSample() {
    if (!active) {
      return 0.0;
    }

    double sample;

    if (isPCMWave()) {
      // Render PCM waveform.
      final len = pcmWaveLength;
      final intPCMPosition = pcmPosition.toInt();
      if (intPCMPosition >= len && !pcmWaveLooped) {
        // We're now past the end of a non-looping PCM waveform so
        // it's time to die.
        deactivate();
        return 0.0;
      }

      // Linear interpolation.
      final firstSample = _getPCMSample(intPCMPosition);
      // We observe that for partial structures with ring modulation
      // the interpolation is not applied to the slave PCM partial.
      // It's assumed that the multiplication circuitry intended to
      // perform the interpolation on the slave PCM partial is
      // borrowed by the ring modulation circuit (or the LA32 chip
      // has a similar lack of resources assigned to each partial
      // pair).
      if (pcmWaveInterpolated) {
        sample =
            firstSample +
            (_getPCMSample(intPCMPosition + 1) - firstSample) *
                (pcmPosition - intPCMPosition);
      } else {
        sample = firstSample;
      }

      var newPCMPosition = pcmPosition + pcmPositionDelta;
      if (pcmWaveLooped) {
        newPCMPosition %= pcmWaveLength;
      }
      pcmPosition = newPCMPosition;
    } else {
      // Render synthesised waveform.

      // Start playing in center of first cosine segment.
      // relWavePos is shifted by a half of cosineLen.
      var relWavePos = wavePos + 0.5 * cosineLen;
      if (relWavePos > waveLen) {
        relWavePos -= waveLen;
      }

      final pulseLen = pulseLenFactor * waveLen;
      var hLen = pulseLen - cosineLen;

      // Ignore pulsewidths too high for given freq.
      if (hLen < 0.0) {
        hLen = 0.0;
      }

      // Produce filtered square wave with 2 cosine waves on slopes.
      final double squareWaveSample;

      // 1st cosine segment.
      if (relWavePos < cosineLen) {
        squareWaveSample = -_fcos(relWavePos / cosineLen);
      } else if
      // high linear segment
      (relWavePos < (cosineLen + hLen)) {
        squareWaveSample = 1.0;
      } else if
      // 2nd cosine segment
      (relWavePos < (2 * cosineLen + hLen)) {
        squareWaveSample = _fcos((relWavePos - (cosineLen + hLen)) / cosineLen);
      } else {
        // low linear segment
        squareWaveSample = -1.0;
      }

      sample = squareWaveSample;

      if (cutoff < _middleCutoffValue) {
        sample *= lowCutoffAttenuationFactor;
      } else {
        // Add resonance sine. Effective for cutoff > 50 only.
        var resSample = 1.0;

        // Resonance decay speed factor.
        var resAmpDecayFactor = _resAmpDecayFactors[resonance >> 2].toDouble();

        // Now relWavePos counts from the middle of first cosine.
        relWavePos = wavePos;

        // negative segments
        if (!(relWavePos < (cosineLen + hLen))) {
          resSample = -resSample;
          relWavePos -= cosineLen + hLen;

          // From the digital captures, the decaying speed of the
          // resonance sine is found a bit different for the positive
          // and the negative segments.
          resAmpDecayFactor += 0.25;
        }

        // Resonance sine WG.
        resSample *= _fsin(relWavePos / cosineLen);

        // Resonance sine amp.
        final resAmpFadeLog2 =
            -0.125 * resAmpDecayFactor * (relWavePos / cosineLen);
        var resAmpFade = _unlogResonanceAmpFade(resAmpFadeLog2);

        // Now relWavePos set negative to the left from center of
        // any cosine.
        relWavePos = wavePos;

        // negative segment
        if (!(wavePos < (waveLen - 0.5 * cosineLen))) {
          relWavePos -= waveLen;
        } else
        // positive segment
        if (!(wavePos < (hLen + 0.5 * cosineLen))) {
          relWavePos -= cosineLen + hLen;
        }

        // To ensure the output wave has no breaks, two different
        // windows are applied to the beginning and the ending of
        // the resonance sine segment.
        if (relWavePos < 0.5 * cosineLen) {
          if (relWavePos < 0.0) {
            // The window is synchronous square sine here.
            resAmpFade *= squareWaveSample * squareWaveSample;
          } else {
            // The window is synchronous sine here.
            resAmpFade *= squareWaveSample < 0
                ? -squareWaveSample
                : squareWaveSample;
          }
        }

        sample += resSample * resAmp * resAmpFade;
      }

      // sawtooth waves
      if (sawtoothWaveform) {
        sample *= _fcos(2 * wavePos / waveLen);
      }

      wavePos++;

      // wavePos isn't supposed to be > waveLen.
      if (wavePos > waveLen) {
        wavePos -= waveLen;
      }
    }

    // Multiply sample with current TVA value.
    sample *= ampFactor;
    return sample;
  }

  /// Deactivate the WG engine.
  void deactivate() {
    active = false;
  }

  /// Return active state of the WG engine.
  bool isActive() {
    return active;
  }

  /// Return true if the WG engine generates PCM wave samples.
  bool isPCMWave() {
    return pcmWaveAddress != null;
  }
}

/// LA32FloatPartialPair contains a structure of two partials being
/// mixed / ring modulated, in the linear (float) space.
///
/// This is a standalone class mirroring [LA32IntPartialPair]
/// method-for-method, rather than sharing the int pair's base class:
/// the Dart `LA32PartialPair` abstraction in la32_wave_generator.dart
/// is shaped around the integer path (log-space WG outputs unlogged
/// to Bit16s samples, with `nextOutSample()` returning an int),
/// whereas this pair holds double master/slave output samples and
/// returns a double. Upstream C++ shares a base only for the
/// PairType dispatch surface; forcing that base here would couple
/// the float path to int-shaped signatures for no shared behaviour,
/// so only [PairType] is imported and reused.
class LA32FloatPartialPair {
  final LA32FloatWaveGenerator master = LA32FloatWaveGenerator();
  final LA32FloatWaveGenerator slave = LA32FloatWaveGenerator();
  bool ringModulated = false;
  bool mixed = false;
  double masterOutputSample = 0.0;
  double slaveOutputSample = 0.0;

  static void initTables(Tables tables) {
    _resAmpDecayFactors = tables.resAmpDecayFactors;
    // Upstream LA32FloatMathImpl::init() builds the math tables;
    // here they are built once at first use, before any sample is
    // generated, so there is nothing to do at this call site.
  }

  // ringModulated should be set to false for the structures with
  // mixing or stereo output; ringModulated should be set to true for
  // the structures with ring modulation. mixed is used for the
  // structures with ring modulation and indicates whether the master
  // partial output is mixed to the ring modulator output.
  void init(bool ringModulated, bool mixed) {
    this.ringModulated = ringModulated;
    this.mixed = mixed;
    masterOutputSample = 0.0;
    slaveOutputSample = 0.0;
  }

  /// Initialise the WG engine for generation of synth partial
  /// samples and set up the invariant parameters.
  void initSynth(
    PairType master,
    bool sawtoothWaveform,
    int pulseWidth,
    int resonance,
  ) {
    if (master == PairType.master) {
      this.master.initSynth(sawtoothWaveform, pulseWidth, resonance);
    } else {
      slave.initSynth(sawtoothWaveform, pulseWidth, resonance);
    }
  }

  /// Initialise the WG engine for generation of PCM partial samples
  /// and set up the invariant parameters.
  void initPCM(
    PairType master,
    Int16List pcmData,
    int pcmOffset,
    int pcmWaveLength,
    bool pcmWaveLooped,
  ) {
    if (master == PairType.master) {
      this.master.initPCM(
        pcmData,
        pcmOffset,
        pcmWaveLength,
        pcmWaveLooped,
        true,
      );
    } else {
      slave.initPCM(
        pcmData,
        pcmOffset,
        pcmWaveLength,
        pcmWaveLooped,
        !ringModulated,
      );
    }
  }

  /// Update parameters with respect to TVP, TVA and TVF; should only
  /// be called when the values change. [amp] is Bit32u upstream.
  void setAmp(PairType master, int amp) {
    if (master == PairType.master) {
      this.master.setAmp(amp);
    } else {
      slave.setAmp(amp);
    }
  }

  /// Update pitch. [pitch] is Bit16u upstream.
  void setPitch(PairType master, int pitch) {
    if (master == PairType.master) {
      this.master.setPitch(pitch);
    } else {
      slave.setPitch(pitch);
    }
  }

  /// Update cutoff. [cutoff] is Bit32u upstream.
  void setCutoff(PairType master, int cutoff) {
    if (master == PairType.master) {
      this.master.setCutoff(cutoff);
    } else {
      slave.setCutoff(cutoff);
    }
  }

  /// Generate the next sample using the current WG parameters.
  void generateNextSample(PairType master) {
    if (master == PairType.master) {
      masterOutputSample = this.master.generateNextSample();
    } else {
      slaveOutputSample = slave.generateNextSample();
    }
  }

  static double _produceDistortedSample(double sample) {
    if (sample < -1.0) {
      return sample + 2.0;
    } else if (1.0 < sample) {
      return sample - 2.0;
    }
    return sample;
  }

  /// Perform mixing / ring modulation and return the result.
  double nextOutSample() {
    // Note, LA32FloatWaveGenerator produces each sample normalised
    // in terms of a single playing partial, so the unity sample
    // corresponds to the internal LA32 logarithmic fixed-point unity
    // sample. However, each logarithmic sample is then unlogged to a
    // 14-bit signed integer value, i.e. the max absolute value is
    // 8192. Thus, considering that samples are further mapped to a
    // 16-bit signed integer, we apply a conversion factor 0.25 to
    // produce properly normalised float samples.
    if (!ringModulated) {
      return 0.25 * (masterOutputSample + slaveOutputSample);
    }
    // SEMI-CONFIRMED: Ring modulation model derived from sample
    // analysis of specially constructed patches which exploit
    // distortion. LA32 ring modulator found to produce distorted
    // output in case if the absolute value of maximal amplitude of
    // one of the input partials exceeds 8191. This is easy to
    // reproduce using synth partials with resonance values close to
    // the maximum. It looks like an integer overflow happens in this
    // case. As the distortion is strictly bound to the amplitude of
    // the complete mixed square + resonance wave in the linear
    // space, it is reasonable to assume the ring modulation is
    // performed also in the linear space by sample multiplication.
    // Most probably the overflow is caused by limited precision of
    // the multiplication circuit as the very similar distortion
    // occurs with panning.
    final ringModulatedSample =
        _produceDistortedSample(masterOutputSample) *
        _produceDistortedSample(slaveOutputSample);
    return 0.25 *
        (mixed
            ? masterOutputSample + ringModulatedSample
            : ringModulatedSample);
  }

  /// Deactivate the WG engine.
  void deactivate(PairType master) {
    if (master == PairType.master) {
      this.master.deactivate();
      masterOutputSample = 0.0;
    } else {
      slave.deactivate();
      slaveOutputSample = 0.0;
    }
  }

  /// Return active state of the WG engine.
  bool isActive(PairType master) {
    return master == PairType.master
        ? this.master.isActive()
        : slave.isActive();
  }
}
