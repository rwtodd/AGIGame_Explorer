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
// Pure-Dart port of LA32WaveGenerator.h / LA32WaveGenerator.cpp from munt
// libmt32emu 2.8.4.

import 'dart:typed_data';

import 'tables.dart';

const int _sineSegmentRelativeLength = 1 << 18;
const int _middleCutoffValue = 128 << 18;
const int _resonanceDecayThresholdCutoffValue = 144 << 18;

// These two tables are accessed extremely often. Keeping the direct pointers
// here significantly improves performance in most cases. (Upstream namespace-
// scope static pointers, bound by LA32IntPartialPair.initTables.)
late Uint16List _exp9;
late Uint16List _logsin9;
// This is accessed less often, but it's still on the critical path.
late Uint8List _resAmpDecayFactors;

/// Sign of a [LogSample] value (upstream anonymous enum in `LogSample`).
enum LogSampleSign { positive, negative }

/// LA32 performs wave generation in the log-space that allows replacing
/// multiplications by cheap additions. As the logarithmic sine is always
/// negative, all the logarithmic values are treated as decrements.
class LogSample {
  // 16-bit fixed point value, includes 12-bit fractional part.
  // 4-bit integer part allows to present any 16-bit sample in the log-space.
  // Obviously, the log value doesn't contain the sign of the resulting sample.
  int logValue;
  LogSampleSign sign;

  LogSample([this.logValue = 0, this.sign = LogSampleSign.positive]);

  /// Copy constructor (upstream assigns LogSample structs by value).
  LogSample.copy(LogSample other)
    : logValue = other.logValue,
      sign = other.sign;
}

/// Upstream `SILENCE` constant: {65535, LogSample::POSITIVE}.
LogSample _silence() => LogSample(65535, LogSampleSign.positive);

/// Current phase of the square wave (upstream anonymous enum).
enum SquareWavePhase {
  positiveRisingSineSegment,
  positiveLinearSegment,
  positiveFallingSineSegment,
  negativeFallingSineSegment,
  negativeLinearSegment,
  negativeRisingSineSegment,
}

/// Current phase of the resonance wave (upstream `ResonancePhase`).
enum ResonancePhase {
  positiveRisingResonanceSineSegment,
  positiveFallingResonanceSineSegment,
  negativeFallingResonanceSineSegment,
  negativeRisingResonanceSineSegment,
}

int _interpolateExp(int fract) {
  final expTabIndex = fract >> 3;
  final extraBits = ~fract & 7;
  final expTabEntry2 = 8191 - _exp9[expTabIndex];
  final expTabEntry1 = expTabIndex == 0
      ? 8191
      : (8191 - _exp9[expTabIndex - 1]);
  // Bit16u result upstream; the value stays within 0..8191 here.
  return (expTabEntry2 + (((expTabEntry1 - expTabEntry2) * extraBits) >> 3)) &
      0xFFFF;
}

int _unlog(LogSample logSample) {
  final intLogValue = logSample.logValue >> 12;
  final fracLogValue = logSample.logValue & 4095;
  final sample = _interpolateExp(fracLogValue) >> intLogValue;
  return logSample.sign == LogSampleSign.positive ? sample : -sample;
}

void _addLogSamples(LogSample logSample1, LogSample logSample2) {
  final logSampleValue = logSample1.logValue + logSample2.logValue;
  logSample1.logValue = logSampleValue < 65536
      ? logSampleValue & 0xFFFF
      : 65535;
  logSample1.sign = logSample1.sign == logSample2.sign
      ? LogSampleSign.positive
      : LogSampleSign.negative;
}

/// LA32WaveGenerator is aimed to represent the exact model of LA32 wave
/// generator. The output square wave is created by adding high / low linear
/// segments in-between the rising and falling cosine segments. Behaviour of a
/// true resonance filter is emulated by adding decaying sine wave. To
/// synthesise sawtooth waves, the resulting square wave is multiplied by
/// synchronous cosine wave.
class LA32WaveGenerator {
  //***************************************************************************
  //  The local copy of partial parameters below
  //***************************************************************************

  bool active = false;

  // True means the resulting square wave is to be multiplied by the
  // synchronous cosine.
  bool sawtoothWaveform = false;

  // Values in range [1..31]; value 1 corresponds to the minimum resonance.
  int resonance = 0; // Bit8u upstream.

  // Processed value in range [0..255]. Values in range [0..128] have no
  // effect and the resulting wave remains symmetrical; value 255 corresponds
  // to the maximum possible asymmetry of the resulting wave.
  int pulseWidth = 0; // Bit8u upstream.

  // Logarithmic PCM sample start address. Upstream is a `const Bit16s*`;
  // here the buffer plus an element offset into it. Null means synth mode
  // (upstream NULL check in isPCMWave()).
  Int16List? pcmWaveAddress;
  int pcmWaveOffset = 0;

  // Logarithmic PCM sample length.
  int pcmWaveLength = 0; // Bit32u upstream (masked where wrap can occur).

  // True for looped logarithmic PCM samples.
  bool pcmWaveLooped = false;

  // False for slave PCM partials in the structures with ring modulation.
  bool pcmWaveInterpolated = false;

  //***************************************************************************
  // Internal variables below
  //***************************************************************************

  // Logarithmic amp of the wave generator, scaled down by factor 2^-10.
  int amp = 0; // Bit32u upstream.

  // The increments applied to wavePosition per sample, depend on pitch.
  int sampleStep = 0; // Bit32u upstream.
  int pcmSampleStep = 0; // Bit32u upstream.

  // Relative position within either the synth wave or the PCM sampled wave.
  int wavePosition = 0; // Bit32u upstream.

  // Relative position within a square wave phase: 262144 (2^18) is the end
  // of a sine phase in the square wave.
  int squareWavePosition = 0; // Bit32u upstream.

  // Relative position within the positive or negative wave segment.
  int resonanceSinePosition = 0; // Bit32u upstream.

  // The amp of the resonance sine wave grows with the resonance value.
  int resonanceAmpSubtraction = 0; // Bit32u upstream.

  // The decay speed of resonance sine wave, depends on the resonance value.
  int resAmpDecayFactor = 0; // Bit32u upstream.

  // The relative lengths of the sine, high and low linear segments in terms
  // of SINE_SEGMENT_RELATIVE_LENGTH, depend on cutoff.
  int highLinearLength = 0; // Bit32u upstream.
  int lowLinearLength = 0; // Bit32u upstream.
  int resonanceWaveLengthFactor = 0; // Bit32u upstream.

  // The square wave decay level, applied when cutoff is below
  // MIDDLE_CUTOFF_VALUE, depends on cutoff.
  int squareWaveAmpSubtraction = 0; // Bit32u upstream.
  // The resonance wave decay level, applied when cutoff is below
  // RESONANCE_DECAY_THRESHOLD_CUTOFF_VALUE, depends on cutoff.
  int resonanceWaveAmpSubtraction = 0; // Bit32u upstream.

  // Fractional part of the pcmPosition.
  int pcmInterpolationFactor = 0; // Bit32u upstream.

  // Current phase of the square wave.
  SquareWavePhase phase = SquareWavePhase.positiveRisingSineSegment;

  // Current phase of the resonance wave.
  ResonancePhase resonancePhase =
      ResonancePhase.positiveRisingResonanceSineSegment;

  // Resulting log-space samples of the square and resonance waves.
  LogSample squareLogSample = LogSample();
  LogSample resonanceLogSample = LogSample();

  // Processed neighbour log-space samples of the PCM wave.
  LogSample firstPCMLogSample = LogSample();
  LogSample secondPCMLogSample = LogSample();

  //***************************************************************************
  // Internal methods below
  //***************************************************************************

  static int getResonanceWaveLengthFactor(int effectiveCutoffValue) {
    var factor = _interpolateExp(~effectiveCutoffValue & 4095);
    factor <<= effectiveCutoffValue >> 12;
    return factor & 0xFFFFFFFF; // Bit32u wrap.
  }

  int getHighLinearLength(int effectiveCutoffValue) {
    // Ratio of positive segment to wave length.
    var effectivePulseWidthValue = 0;
    if (pulseWidth > 128) {
      effectivePulseWidthValue = (pulseWidth - 128) << 6;
    }

    if (effectivePulseWidthValue < effectiveCutoffValue) {
      final expArg = effectiveCutoffValue - effectivePulseWidthValue;
      var length = _interpolateExp(~expArg & 4095);
      length <<= 7 + (expArg >> 12);
      // Bit32u subtraction; wraps to a large value upstream if the shifted
      // length is smaller than two sine segments.
      length = (length - 2 * _sineSegmentRelativeLength) & 0xFFFFFFFF;
      return length;
    }
    return 0;
  }

  void computePositions() {
    // Assuming 12-bit multiplication used here. Bit32u product upstream;
    // masked for faithfulness (values stay in 32-bit range for valid inputs).
    squareWavePosition = resonanceSinePosition =
        ((wavePosition >> 8) * (resonanceWaveLengthFactor >> 4)) & 0xFFFFFFFF;
    if (squareWavePosition < _sineSegmentRelativeLength) {
      phase = SquareWavePhase.positiveRisingSineSegment;
      return;
    }
    squareWavePosition -= _sineSegmentRelativeLength;
    if (squareWavePosition < highLinearLength) {
      phase = SquareWavePhase.positiveLinearSegment;
      return;
    }
    squareWavePosition -= highLinearLength;
    if (squareWavePosition < _sineSegmentRelativeLength) {
      phase = SquareWavePhase.positiveFallingSineSegment;
      return;
    }
    squareWavePosition -= _sineSegmentRelativeLength;
    resonanceSinePosition = squareWavePosition;
    if (squareWavePosition < _sineSegmentRelativeLength) {
      phase = SquareWavePhase.negativeFallingSineSegment;
      return;
    }
    squareWavePosition -= _sineSegmentRelativeLength;
    if (squareWavePosition < lowLinearLength) {
      phase = SquareWavePhase.negativeLinearSegment;
      return;
    }
    squareWavePosition -= lowLinearLength;
    phase = SquareWavePhase.negativeRisingSineSegment;
  }

  void advancePosition() {
    // Bit32u addition upstream; mask before the modulo to match wrap.
    wavePosition =
        ((wavePosition + sampleStep) & 0xFFFFFFFF) %
        (4 * _sineSegmentRelativeLength);
    computePositions();
    resonancePhase =
        ResonancePhase.values[(((resonanceSinePosition >> 18) +
                (phase.index > SquareWavePhase.positiveFallingSineSegment.index
                    ? 2
                    : 0)) &
            3)];
  }

  void generateNextSquareWaveLogSample() {
    int logSampleValue;
    switch (phase) {
      case SquareWavePhase.positiveRisingSineSegment:
      case SquareWavePhase.negativeFallingSineSegment:
        logSampleValue = _logsin9[(squareWavePosition >> 9) & 511];
        break;
      case SquareWavePhase.positiveFallingSineSegment:
      case SquareWavePhase.negativeRisingSineSegment:
        // ~x is the 32-bit bitwise NOT upstream; & 511 selects the low
        // 9 bits, identical for Dart's 64-bit ~ on these values.
        logSampleValue = _logsin9[~(squareWavePosition >> 9) & 511];
        break;
      case SquareWavePhase.positiveLinearSegment:
      case SquareWavePhase.negativeLinearSegment:
        logSampleValue = 0;
        break;
    }
    logSampleValue <<= 2;
    // Bit32u arithmetic upstream; mask so the clamp below matches wrap.
    logSampleValue =
        (logSampleValue + amp + squareWaveAmpSubtraction) & 0xFFFFFFFF;

    squareLogSample.logValue = logSampleValue < 65536
        ? logSampleValue & 0xFFFF
        : 65535;
    squareLogSample.sign =
        phase.index < SquareWavePhase.negativeFallingSineSegment.index
        ? LogSampleSign.positive
        : LogSampleSign.negative;
  }

  void generateNextResonanceWaveLogSample() {
    int logSampleValue;
    if (resonancePhase == ResonancePhase.positiveFallingResonanceSineSegment ||
        resonancePhase == ResonancePhase.negativeRisingResonanceSineSegment) {
      logSampleValue = _logsin9[~(resonanceSinePosition >> 9) & 511];
    } else {
      logSampleValue = _logsin9[(resonanceSinePosition >> 9) & 511];
    }
    logSampleValue <<= 2;
    logSampleValue = (logSampleValue + amp) & 0xFFFFFFFF; // Bit32u wrap.

    // From the digital captures, the decaying speed of the resonance sine is
    // found a bit different for the positive and the negative segments.
    final decayFactor =
        phase.index < SquareWavePhase.negativeFallingSineSegment.index
        ? resAmpDecayFactor
        : resAmpDecayFactor + 1;
    logSampleValue =
        (logSampleValue +
            resonanceAmpSubtraction +
            (((resonanceSinePosition >> 4) * decayFactor) >> 8)) &
        0xFFFFFFFF; // Bit32u wrap.

    // To ensure the output wave has no breaks, two different windows are
    // applied to the beginning and the ending of the resonance sine segment.
    if (phase == SquareWavePhase.positiveRisingSineSegment ||
        phase == SquareWavePhase.negativeFallingSineSegment) {
      // The window is synchronous sine here.
      logSampleValue =
          (logSampleValue + (_logsin9[(squareWavePosition >> 9) & 511] << 2)) &
          0xFFFFFFFF; // Bit32u wrap.
    } else if (phase == SquareWavePhase.positiveFallingSineSegment ||
        phase == SquareWavePhase.negativeRisingSineSegment) {
      // The window is synchronous square sine here.
      logSampleValue =
          (logSampleValue + (_logsin9[~(squareWavePosition >> 9) & 511] << 3)) &
          0xFFFFFFFF; // Bit32u wrap.
    }

    logSampleValue =
        (logSampleValue + resonanceWaveAmpSubtraction) & 0xFFFFFFFF;

    // After all the amp decrements are added, it should be safe now to
    // adjust the amp of the resonance wave to what we see on captures.
    // Bit32u subtraction upstream: underflow wraps to a large value, which
    // the clamp below then saturates to 65535. The mask reproduces that.
    logSampleValue = (logSampleValue - (1 << 12)) & 0xFFFFFFFF;

    resonanceLogSample.logValue = logSampleValue < 65536
        ? logSampleValue & 0xFFFF
        : 65535;
    resonanceLogSample.sign =
        resonancePhase.index <
            ResonancePhase.negativeFallingResonanceSineSegment.index
        ? LogSampleSign.positive
        : LogSampleSign.negative;
  }

  void generateNextSawtoothCosineLogSample(LogSample logSample) {
    // Bit32u addition upstream; mask for faithfulness.
    final sawtoothCosinePosition = (wavePosition + (1 << 18)) & 0xFFFFFFFF;
    if ((sawtoothCosinePosition & (1 << 18)) > 0) {
      logSample.logValue = _logsin9[~(sawtoothCosinePosition >> 9) & 511];
    } else {
      logSample.logValue = _logsin9[(sawtoothCosinePosition >> 9) & 511];
    }
    logSample.logValue <<= 2;
    logSample.sign = ((sawtoothCosinePosition & (1 << 19)) == 0)
        ? LogSampleSign.positive
        : LogSampleSign.negative;
  }

  void pcmSampleToLogSample(LogSample logSample, int pcmSample) {
    // pcmSample is a Bit16s (signed 16-bit) upstream.
    var logSampleValue = (32787 - (pcmSample & 32767)) << 1;
    logSampleValue = (logSampleValue + amp) & 0xFFFFFFFF; // Bit32u wrap.
    logSample.logValue = logSampleValue < 65536
        ? logSampleValue & 0xFFFF
        : 65535;
    logSample.sign = pcmSample < 0
        ? LogSampleSign.negative
        : LogSampleSign.positive;
  }

  void generateNextPCMWaveLogSamples() {
    pcmInterpolationFactor = (wavePosition & 255) >> 1;
    var pcmWaveTableIx = wavePosition >> 8;
    pcmSampleToLogSample(
      firstPCMLogSample,
      pcmWaveAddress![pcmWaveOffset + pcmWaveTableIx],
    );
    if (pcmWaveInterpolated) {
      pcmWaveTableIx++;
      if (pcmWaveTableIx < pcmWaveLength) {
        pcmSampleToLogSample(
          secondPCMLogSample,
          pcmWaveAddress![pcmWaveOffset + pcmWaveTableIx],
        );
      } else {
        if (pcmWaveLooped) {
          pcmWaveTableIx -= pcmWaveLength;
          pcmSampleToLogSample(
            secondPCMLogSample,
            pcmWaveAddress![pcmWaveOffset + pcmWaveTableIx],
          );
        } else {
          secondPCMLogSample = _silence();
        }
      }
    } else {
      secondPCMLogSample = _silence();
    }
    // Bit32u addition upstream; mask for faithfulness.
    wavePosition = (wavePosition + pcmSampleStep) & 0xFFFFFFFF;
    if (wavePosition >= (pcmWaveLength << 8)) {
      if (pcmWaveLooped) {
        wavePosition =
            (wavePosition - (pcmWaveLength << 8)) & 0xFFFFFFFF; // Bit32u wrap.
      } else {
        deactivate();
      }
    }
  }

  //***************************************************************************
  // Public methods below
  //***************************************************************************

  /// Initialise the WG engine for generation of synth partial samples and
  /// set up the invariant parameters.
  void initSynth(bool sawtoothWaveform, int pulseWidth, int resonance) {
    this.sawtoothWaveform = sawtoothWaveform;
    this.pulseWidth = pulseWidth & 0xFF; // Bit8u parameter upstream.
    this.resonance = resonance & 0xFF; // Bit8u parameter upstream.

    wavePosition = 0;

    squareWavePosition = 0;
    phase = SquareWavePhase.positiveRisingSineSegment;

    resonanceSinePosition = 0;
    resonancePhase = ResonancePhase.positiveRisingResonanceSineSegment;
    // Bit32u upstream; masked in case resonance exceeds 32.
    resonanceAmpSubtraction = ((32 - this.resonance) << 10) & 0xFFFFFFFF;
    resAmpDecayFactor = _resAmpDecayFactors[this.resonance >> 2] << 2;

    setAmp(0);
    setPitch(0);
    setCutoff(0);

    pcmWaveAddress = null;
    pcmWaveOffset = 0;
    active = true;
  }

  /// Initialise the WG engine for generation of PCM partial samples and set
  /// up the invariant parameters. [pcmData] plays the upstream
  /// `const Bit16s* pcmWaveAddress`; [pcmOffset] is the element offset of
  /// the wave start inside it.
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

    setAmp(0);
    setPitch(0);

    wavePosition = 0;
    active = true;
  }

  /// Logarithmic amp of the wave generator. [amp] is Bit32u upstream.
  void setAmp(int amp) {
    this.amp = (amp & 0xFFFFFFFF) >> 10; // Bit32u shift upstream.
  }

  /// Logarithmic frequency of the resulting wave. [pitch] is Bit16u.
  void setPitch(int pitch) {
    pitch &= 0xFFFF; // Bit16u parameter upstream.
    var newStep = _interpolateExp(~pitch & 4095);
    newStep <<= pitch >> 12;
    newStep &= 0xFFFFFFFF; // Bit32u wrap.
    if (isPCMWave()) {
      pcmSampleStep = newStep >> 9;
    } else {
      sampleStep = (newStep >> 8) & ~1;
      sampleStep &= 0xFFFFFFFF; // Bit32u wrap.
    }
  }

  /// Composed of the base cutoff in range [78..178] left-shifted by 18 bits
  /// and the TVF modifier. [cutoff] is Bit32u upstream.
  void setCutoff(int cutoffVal) {
    cutoffVal &= 0xFFFFFFFF; // Bit32u parameter upstream.
    final effectiveCutoffValue = (cutoffVal > _middleCutoffValue)
        ? (cutoffVal - _middleCutoffValue) >> 10
        : 0;
    resonanceWaveLengthFactor = getResonanceWaveLengthFactor(
      effectiveCutoffValue,
    );
    highLinearLength = getHighLinearLength(effectiveCutoffValue);
    // Bit32u arithmetic upstream; mask to reproduce the wrap.
    lowLinearLength =
        ((resonanceWaveLengthFactor << 8) -
            4 * _sineSegmentRelativeLength -
            highLinearLength) &
        0xFFFFFFFF;

    if (cutoffVal < _middleCutoffValue) {
      squareWaveAmpSubtraction = (_middleCutoffValue - cutoffVal) >> 9;
      resonanceWaveAmpSubtraction =
          31743 + ((_middleCutoffValue - cutoffVal) >> 9);
    } else if (cutoffVal < _resonanceDecayThresholdCutoffValue) {
      squareWaveAmpSubtraction = 0;
      final sineIx = (cutoffVal - _middleCutoffValue) >> 13;
      resonanceWaveAmpSubtraction = _logsin9[sineIx] << 2;
    } else {
      squareWaveAmpSubtraction = 0;
      resonanceWaveAmpSubtraction = 0;
    }
  }

  /// Generate the next sample using the current WG parameters.
  void generateNextSample() {
    if (!active) {
      return;
    }

    if (isPCMWave()) {
      generateNextPCMWaveLogSamples();
      return;
    }

    generateNextSquareWaveLogSample();
    generateNextResonanceWaveLogSample();
    if (sawtoothWaveform) {
      final cosineLogSample = LogSample();
      generateNextSawtoothCosineLogSample(cosineLogSample);
      _addLogSamples(squareLogSample, cosineLogSample);
      _addLogSamples(resonanceLogSample, cosineLogSample);
    }
    advancePosition();
  }

  /// WG output in the log-space consists of two components which are to be
  /// added (or ring modulated) in the linear-space afterwards.
  LogSample getOutputLogSample(bool first) {
    if (!isActive()) {
      return _silence();
    }
    if (isPCMWave()) {
      return first ? firstPCMLogSample : secondPCMLogSample;
    }
    return first ? squareLogSample : resonanceLogSample;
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

  /// Return current PCM interpolation factor.
  int getPCMInterpolationFactor() {
    return pcmInterpolationFactor;
  }
}

/// Which half of an [LA32PartialPair] a call addresses (upstream `PairType`).
enum PairType { master, slave }

/// LA32PartialPair contains a structure of two partials being mixed / ring
/// modulated.
abstract class LA32PartialPair {
  /// ringModulated should be set to false for the structures with mixing or
  /// stereo output; ringModulated should be set to true for the structures
  /// with ring modulation. mixed is used for the structures with ring
  /// modulation and indicates whether the master partial output is mixed to
  /// the ring modulator output.
  void init(bool ringModulated, bool mixed);

  /// Initialise the WG engine for generation of synth partial samples and
  /// set up the invariant parameters.
  void initSynth(
    PairType master,
    bool sawtoothWaveform,
    int pulseWidth,
    int resonance,
  );

  /// Initialise the WG engine for generation of PCM partial samples and set
  /// up the invariant parameters.
  void initPCM(
    PairType master,
    Int16List pcmData,
    int pcmOffset,
    int pcmWaveLength,
    bool pcmWaveLooped,
  );

  /// Deactivate the WG engine.
  void deactivate(PairType master);
}

/// Integer-path partial pair: mixing / ring modulation in the linear space
/// after unlogging the WG outputs.
class LA32IntPartialPair implements LA32PartialPair {
  final LA32WaveGenerator master = LA32WaveGenerator();
  final LA32WaveGenerator slave = LA32WaveGenerator();
  bool ringModulated = false;
  bool mixed = false;

  static void initTables(Tables tables) {
    _exp9 = tables.exp9;
    _logsin9 = tables.logsin9;
    _resAmpDecayFactors = tables.resAmpDecayFactors;
  }

  // ringModulated should be set to false for the structures with mixing or
  // stereo output; ringModulated should be set to true for the structures
  // with ring modulation. mixed is used for the structures with ring
  // modulation and indicates whether the master partial output is mixed to
  // the ring modulator output.
  @override
  void init(bool ringModulated, bool mixed) {
    this.ringModulated = ringModulated;
    this.mixed = mixed;
  }

  /// Initialise the WG engine for generation of synth partial samples and
  /// set up the invariant parameters.
  @override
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

  /// Initialise the WG engine for generation of PCM partial samples and set
  /// up the invariant parameters.
  @override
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

  /// Update parameters with respect to TVP, TVA and TVF; should only be
  /// called when the values change. [amp] is Bit32u upstream.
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
      this.master.generateNextSample();
    } else {
      slave.generateNextSample();
    }
  }

  static int _unlogAndMixWGOutput(LA32WaveGenerator wg) {
    if (!wg.isActive()) {
      return 0;
    }
    final firstSample = _unlog(wg.getOutputLogSample(true));
    final secondSample = _unlog(wg.getOutputLogSample(false));
    if (wg.isPCMWave()) {
      // Bit16s truncation upstream: toSigned(16) reproduces the cast.
      return (firstSample +
              (((secondSample - firstSample) *
                      wg.getPCMInterpolationFactor()) >>
                  7))
          .toSigned(16);
    }
    // Bit16s return upstream; sum of the two unlogged samples.
    return (firstSample + secondSample).toSigned(16);
  }

  static int _produceDistortedSample(int sample) {
    // Bit16s upstream: mask / sign-extend to 13 data bits, then cast back.
    return (((sample & 0x2000) == 0) ? (sample & 0x1fff) : (sample | ~0x1fff))
        .toSigned(16);
  }

  /// Perform mixing / ring modulation of WG output and return the result.
  /// Although LA32 applies panning itself, we assume it is applied in the
  /// mixer, not within a pair. Bit16s upstream.
  int nextOutSample() {
    if (!ringModulated) {
      // Bit16s addition upstream (int promotion, then Bit16s truncation).
      return (_unlogAndMixWGOutput(master) + _unlogAndMixWGOutput(slave))
          .toSigned(16);
    }

    final masterSample = _unlogAndMixWGOutput(
      master,
    ); // Store master partial sample for further mixing.

    // SEMI-CONFIRMED from sample analysis: for partial structures with ring
    // modulation the interpolation is not applied to the slave PCM partial.
    final slaveSample = slave.isPCMWave()
        ? _unlog(slave.getOutputLogSample(true))
        : _unlogAndMixWGOutput(slave);

    // SEMI-CONFIRMED: Ring modulation model derived from sample analysis of
    // specially constructed patches which exploit distortion. The overflow
    // is caused by limited precision of the multiplication circuit.
    // (Bit32s operands, arithmetic >>13, then Bit16s cast upstream.)
    final ringModulatedSample =
        ((_produceDistortedSample(masterSample) *
                    _produceDistortedSample(slaveSample)) >>
                13)
            .toSigned(16);

    return mixed
        ? (masterSample + ringModulatedSample).toSigned(16)
        : ringModulatedSample;
  }

  /// Deactivate the WG engine.
  @override
  void deactivate(PairType master) {
    if (master == PairType.master) {
      this.master.deactivate();
    } else {
      slave.deactivate();
    }
  }

  /// Return active state of the WG engine.
  bool isActive(PairType master) {
    return master == PairType.master
        ? this.master.isActive()
        : slave.isActive();
  }
}
