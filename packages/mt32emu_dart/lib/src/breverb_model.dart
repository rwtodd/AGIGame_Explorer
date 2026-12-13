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
// Pure-Dart port of BReverbModel.h and BReverbModel.cpp from munt
// libmt32emu 2.8.4.
//
// Upstream instantiates BReverbModelImpl<IntSample> for
// RendererType_BIT16S and BReverbModelImpl<FloatSample> for
// RendererType_FLOAT. This port drops the rendererType parameter:
// createBReverbModel(mode, mt32CompatibleModel) returns the IntSample
// implementation and createBReverbModelFloat(mode,
// mt32CompatibleModel) returns the FloatSample implementation. The
// mismatched-renderer overloads mirror upstream: calling process()
// on a float model or processFloat() on an int model returns false.
//
// FLOAT SEMANTICS: upstream computes in C++ float (binary32); Dart
// computes in double (binary64). No per-operation rounding to
// binary32 is applied, so results may differ from upstream float in
// the last bits; tests are tolerance-based (0.05 absolute on the
// golden impulse windows). Internal float ring buffers are
// Float64List; caller buffers are Float32List views treated as
// 0-based (callers pass sublistView), with samples in Int16 scale
// exactly as upstream FloatSample (which may exceed the Int16 range:
// upstream Synth::clipSampleEx(float) is the identity, and this port
// mirrors that - no clamping on the float path).
//
// MT32EMU_BOSS_REVERB_PRECISE_MODE is 0 in the reference build
// (internals.h), so the non-precise branches are transliterated:
// weirdMul is (sample * mask) >> 8, quarterSample is sample >> 2,
// addAllpassNoise is the identity (upstream sample - 1 only applies
// under precise mode), and mixCombs clips a single sum.
//
// Dart int is 64-bit while upstream IntSample is Bit16s (int16_t) and
// IntSampleEx is Bit32s (int32_t). Every place upstream assigns an
// int expression to an IntSample (truncating to 16 bits) is marked
// with _i16 (toSigned(16)); sums that upstream computes in
// IntSampleEx/Bit32s fit Dart int exactly and need no mask, only the
// clipSampleEx clamp.

import 'dart:typed_data';

import 'enumerations.dart';

/// Port of upstream `BReverbModel` (BReverbModel.h).
///
/// The [BReverbModel.process] and [BReverbModel.processFloat] lists
/// are 0-based views: callers pass sublist views (e.g. via
/// `Int16List.sublistView(buffer, offsetInSamples)`, whose start is
/// an element index) starting at the first frame to process, and the
/// first `numSamples` entries of each list are read/written,
/// mirroring upstream's raw pointers plus a frame count.
abstract class BReverbModel {
  /// Factory port of `BReverbModel::createBReverbModel` for the
  /// BIT16S (IntSample) renderer.
  ///
  /// Deviation from upstream: the `rendererType` parameter is dropped
  /// in favour of the two factories; see [createBReverbModelFloat].
  static BReverbModel createBReverbModel(
    ReverbMode mode,
    bool mt32CompatibleModel,
  ) {
    return _BReverbModelImpl(mode, mt32CompatibleModel);
  }

  /// Factory port of `BReverbModel::createBReverbModel` for the
  /// FLOAT (FloatSample) renderer.
  static BReverbModel createBReverbModelFloat(
    ReverbMode mode,
    bool mt32CompatibleModel,
  ) {
    return _BReverbModelFloatImpl(mode, mt32CompatibleModel);
  }

  bool isOpen();

  // After construction or a close(), open() must be called at least
  // once before any other call (with the exception of close()).
  void open();

  // May be called multiple times without an open() in between.
  void close();

  void mute();

  void setParameters(int time, int level);

  bool isActive();

  bool isMT32Compatible(ReverbMode mode);

  bool process(
    Int16List inLeft,
    Int16List inRight,
    Int16List outLeft,
    Int16List outRight,
    int numSamples,
  );

  /// Float overload of [process]. Returns false on an int model,
  /// mirroring upstream's mismatched-renderer overload.
  bool processFloat(
    Float32List inLeft,
    Float32List inRight,
    Float32List outLeft,
    Float32List outRight,
    int numSamples,
  );
}

// Because LA-32 chip makes it's output available to process by the Boss
// chip with a significant delay, the Boss chip puts to the buffer the
// LA32 dry output when it is ready and performs processing of the
// previously latched data.
const int _processDelay = 1; // PROCESS_DELAY

const int _mode3AdditionalDelay = 1; // MODE_3_ADDITIONAL_DELAY
const int _mode3FeedbackDelay = 1; // MODE_3_FEEDBACK_DELAY

// Avoid denormals degrading performance, using biased input. Only
// used by the FloatSample path (addDCBias is the identity for int).
const double _bias = 1e-20; // BIAS (FloatSample, 1e-20f upstream)

// Port of Synth::clipSampleEx(Bit32s) from Synth.h: clamp to
// [-32768, 32767]. Kept private to this file per the port brief; the
// full Synth port will supersede it.
int _clipSampleEx(int sampleEx) {
  if (sampleEx >= -0x8000 && sampleEx <= 0x7FFF) {
    return sampleEx;
  }
  return (sampleEx >> 31) ^ 0x7FFF;
}

// Truncate to IntSample (Bit16s): upstream assigns int expressions to
// Bit16s variables at each marked spot.
int _i16(int x) => x.toSigned(16);

// Port of the non-precise IntSample weirdMul: (sample * addMask) >> 8,
// then truncated to IntSample. The carryMask parameter (upstream's
// third argument) is unused in the non-precise branch; it is kept
// optional so call sites mirror upstream's three-argument form.
int _weirdMul(int sample, int addMask, [int carryMask = 0]) =>
    _i16((sample * addMask) >> 8);

// Port of IntSample halveSample.
int _halveSample(int sample) => sample >> 1;

// Port of the non-precise IntSample quarterSample: sample >> 2.
int _quarterSample(int sample) => sample >> 2;

// Port of non-precise mixCombs for IntSample: a single clipSampleEx
// over the IntSampleEx sum out1 + (out1 >> 1) + out2 + (out2 >> 1) +
// out3. The sum fits Bit32s upstream and Dart int alike, so no
// 32-bit mask is needed.
int _mixCombs(int out1, int out2, int out3) {
  return _clipSampleEx(out1 + (out1 >> 1) + out2 + (out2 >> 1) + out3);
}

// ---- FloatSample specialisations (double math, see file header) ----

// Port of Synth::clipSampleEx(float) from Synth.h: the identity
// upstream, kept as a named call so float call sites mirror the
// int path line-for-line.
double _clipSampleExFloat(double sampleEx) => sampleEx;

// Port of the FloatSample weirdMul: sample * addMask / 256.0.
// The carryMask parameter is unused upstream (voided) and omitted.
double _weirdMulFloat(double sample, int addMask) => sample * addMask / 256.0;

// Port of FloatSample halveSample.
double _halveSampleFloat(double sample) => 0.5 * sample;

// Port of FloatSample quarterSample.
double _quarterSampleFloat(double sample) => 0.25 * sample;

// Port of FloatSample addDCBias.
double _addDCBiasFloat(double sample) => sample + _bias;

// Port of FloatSample addAllpassNoise: the identity.
double _addAllpassNoiseFloat(double sample) => sample;

// Port of mixCombs for FloatSample: 1.5 * (out1 + out2) + out3,
// wrapped in the (identity) float clipSampleEx as upstream does.
double _mixCombsFloat(double out1, double out2, double out3) {
  return _clipSampleExFloat(1.5 * (out1 + out2) + out3);
}

class _BReverbSettings {
  final int numberOfAllpasses;
  final List<int>? allpassSizes;
  final int numberOfCombs;
  final List<int> combSizes;
  final List<int> outLPositions;
  final List<int> outRPositions;
  final List<int> filterFactors;
  final List<int> feedbackFactors;
  final List<int> dryAmps;
  final List<int> wetLevels;
  final int lpfAmp;

  const _BReverbSettings(
    this.numberOfAllpasses,
    this.allpassSizes,
    this.numberOfCombs,
    this.combSizes,
    this.outLPositions,
    this.outRPositions,
    this.filterFactors,
    this.feedbackFactors,
    this.dryAmps,
    this.wetLevels,
    this.lpfAmp,
  );
}

// Default reverb settings for "new" reverb model implemented in
// CM-32L / LAPC-I (getCM32L_LAPCSettings).
final List<_BReverbSettings> _cm32lSettings = [
  // MODE_0 (room)
  _BReverbSettings(
    3,
    const [994, 729, 78],
    4,
    const [705 + _processDelay, 2349, 2839, 3632],
    const [2349, 141, 1960],
    const [1174, 1570, 145],
    const [0xA0, 0x60, 0x60, 0x60],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
    ],
    const [0xA0, 0xA0, 0xA0, 0xA0, 0xB0, 0xB0, 0xB0, 0xD0],
    const [0x10, 0x30, 0x50, 0x70, 0x90, 0xC0, 0xF0, 0xF0],
    0x60,
  ),
  // MODE_1 (hall)
  _BReverbSettings(
    3,
    const [1324, 809, 176],
    4,
    const [961 + _processDelay, 2619, 3545, 4519],
    const [2618, 1760, 4518],
    const [1300, 3532, 2274],
    const [0x80, 0x60, 0x60, 0x60],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x28,
      0x48,
      0x60,
      0x70,
      0x78,
      0x80,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x70,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
    ],
    const [0xA0, 0xA0, 0xB0, 0xB0, 0xB0, 0xB0, 0xB0, 0xE0],
    const [0x10, 0x30, 0x50, 0x70, 0x90, 0xC0, 0xF0, 0xF0],
    0x60,
  ),
  // MODE_2 (plate)
  _BReverbSettings(
    3,
    const [969, 644, 157],
    4,
    const [116 + _processDelay, 2259, 2839, 3539],
    const [2259, 718, 1769],
    const [1136, 2128, 1],
    const [0, 0x20, 0x20, 0x20],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x30,
      0x58,
      0x78,
      0x88,
      0xA0,
      0xB8,
      0xC0,
      0xD0,
      0x30,
      0x58,
      0x78,
      0x88,
      0xA0,
      0xB8,
      0xC0,
      0xD0,
      0x30,
      0x58,
      0x78,
      0x88,
      0xA0,
      0xB8,
      0xC0,
      0xD0,
    ],
    const [0xA0, 0xA0, 0xB0, 0xB0, 0xB0, 0xB0, 0xC0, 0xE0],
    const [0x10, 0x30, 0x50, 0x70, 0x90, 0xC0, 0xF0, 0xF0],
    0x80,
  ),
  // MODE_3 (tap delay)
  _BReverbSettings(
    0,
    null,
    1,
    const [16000 + _mode3FeedbackDelay + _processDelay + _mode3AdditionalDelay],
    const [400, 624, 960, 1488, 2256, 3472, 5280, 8000],
    const [800, 1248, 1920, 2976, 4512, 6944, 10560, 16000],
    const [0x68],
    const [0x68, 0x60],
    const [
      0x20,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
      0x20,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
      0x50,
    ],
    const [0x18, 0x18, 0x28, 0x40, 0x60, 0x80, 0xA8, 0xF8],
    0,
  ),
];

// Default reverb settings for "old" reverb model implemented in MT-32
// (getMT32Settings).
final List<_BReverbSettings> _mt32Settings = [
  // MODE_0 (room)
  _BReverbSettings(
    3,
    const [994, 729, 78],
    4,
    const [575 + _processDelay, 2040, 2752, 3629],
    const [2040, 687, 1814],
    const [1019, 2072, 1],
    const [0xB0, 0x60, 0x60, 0x60],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x28,
      0x48,
      0x60,
      0x70,
      0x78,
      0x80,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
    ],
    const [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80],
    const [0x10, 0x20, 0x30, 0x40, 0x50, 0x70, 0xA0, 0xE0],
    0x80,
  ),
  // MODE_1 (hall)
  _BReverbSettings(
    3,
    const [1324, 809, 176],
    4,
    const [961 + _processDelay, 2619, 3545, 4519],
    const [2618, 1760, 4518],
    const [1300, 3532, 2274],
    const [0x90, 0x60, 0x60, 0x60],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x28,
      0x48,
      0x60,
      0x70,
      0x78,
      0x80,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
    ],
    const [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80],
    const [0x10, 0x20, 0x30, 0x40, 0x50, 0x70, 0xA0, 0xE0],
    0x80,
  ),
  // MODE_2 (plate)
  _BReverbSettings(
    3,
    const [969, 644, 157],
    4,
    const [116 + _processDelay, 2259, 2839, 3539],
    const [2259, 718, 1769],
    const [1136, 2128, 1],
    const [0, 0x60, 0x60, 0x60],
    const [
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x28,
      0x48,
      0x60,
      0x70,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
      0x28,
      0x48,
      0x60,
      0x78,
      0x80,
      0x88,
      0x90,
      0x98,
    ],
    const [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80],
    const [0x10, 0x20, 0x30, 0x40, 0x50, 0x70, 0xA0, 0xE0],
    0x80,
  ),
  // MODE_3 (tap delay)
  _BReverbSettings(
    0,
    null,
    1,
    const [16000 + _mode3FeedbackDelay + _processDelay + _mode3AdditionalDelay],
    const [400, 624, 960, 1488, 2256, 3472, 5280, 8000],
    const [800, 1248, 1920, 2976, 4512, 6944, 10560, 16000],
    const [0x68],
    const [0x68, 0x60],
    const [
      0x10,
      0x10,
      0x20,
      0x20,
      0x20,
      0x20,
      0x20,
      0x20,
      0x10,
      0x20,
      0x20,
      0x10,
      0x20,
      0x10,
      0x20,
      0x10,
    ],
    const [0x08, 0x18, 0x28, 0x40, 0x60, 0x80, 0xA8, 0xF8],
    0,
  ),
];

_BReverbSettings _getMT32Settings(ReverbMode mode) => _mt32Settings[mode.index];

_BReverbSettings _getCM32LSettings(ReverbMode mode) =>
    _cm32lSettings[mode.index];

// Port of RingBuffer<IntSample>. Int16List stores already wrap to
// 16 bits on assignment, but internal arithmetic results are passed
// through _i16 before storing so the values are explicit.
class _RingBuffer {
  final Int16List buffer;
  final int size;
  int index = 0;

  _RingBuffer(this.size) : buffer = Int16List(size);

  int next() {
    if (++index >= size) {
      index = 0;
    }
    return buffer[index];
  }

  bool isEmpty() {
    // IntSample specialization: sampleValueThreshold() == 8.
    for (var i = 0; i < size; i++) {
      final v = buffer[i];
      if (v < -8 || v > 8) return false;
    }
    return true;
  }

  void mute() {
    buffer.fillRange(0, size, 0);
  }
}

// Port of AllpassFilter<IntSample>.
class _AllpassFilter extends _RingBuffer {
  _AllpassFilter(super.size);

  // This model corresponds to the allpass filter implementation of
  // the real CM-32L device found from sample analysis.
  int process(int input) {
    final bufferOut = next();

    // store input - feedback / 2 (truncated to IntSample on store)
    buffer[index] = _i16(input - _halveSample(bufferOut));

    // return buffer output + feedforward / 2 (truncated to IntSample)
    return _i16(bufferOut + _halveSample(buffer[index]));
  }
}

// Port of CombFilter<IntSample>.
class _CombFilter extends _RingBuffer {
  final int filterFactor;
  int feedbackFactor = 0;

  _CombFilter(super.size, this.filterFactor);

  // This model corresponds to the comb filter implementation of the
  // real CM-32L device.
  void process(int input) {
    // the previously stored value
    final last = buffer[index];

    // prepare input + feedback (truncated to IntSample)
    final filterIn = _i16(input + _weirdMul(next(), feedbackFactor, 0xF0));

    // store input + feedback processed by a low-pass filter
    // (truncated to IntSample on store)
    buffer[index] = _i16(_weirdMul(last, filterFactor, 0xC0) - filterIn);
  }

  int getOutputAt(int outIndex) {
    return buffer[(size + index - outIndex) % size];
  }

  void setFeedbackFactor(int useFeedbackFactor) {
    feedbackFactor = useFeedbackFactor;
  }
}

// Port of DelayWithLowPassFilter<IntSample>.
class _DelayWithLowPassFilter extends _CombFilter {
  int amp;

  _DelayWithLowPassFilter(super.size, super.filterFactor, this.amp);

  @override
  void process(int input) {
    // the previously stored value
    final last = buffer[index];

    // move to the next index
    next();

    // low-pass filter process (truncated to IntSample)
    final lpfOut = _i16(_weirdMul(last, filterFactor, 0xFF) + input);

    // store lpfOut multiplied by LPF amp factor
    buffer[index] = _weirdMul(lpfOut, amp, 0xFF);
  }
}

// Port of TapDelayCombFilter<IntSample>.
class _TapDelayCombFilter extends _CombFilter {
  int outL = 0;
  int outR = 0;

  _TapDelayCombFilter(super.size, super.filterFactor);

  @override
  void process(int input) {
    // the previously stored value
    final last = buffer[index];

    // move to the next index
    next();

    // prepare input + feedback
    // Actually, the size of the filter varies with the TIME
    // parameter, the feedback sample is taken from the position just
    // below the right output (truncated to IntSample).
    final filterIn = _i16(
      input +
          _weirdMul(
            getOutputAt(outR + _mode3FeedbackDelay),
            feedbackFactor,
            0xF0,
          ),
    );

    // store input + feedback processed by a low-pass filter
    // (truncated to IntSample on store)
    buffer[index] = _i16(_weirdMul(last, filterFactor, 0xF0) - filterIn);
  }

  int getLeftOutput() {
    return getOutputAt(outL + _processDelay + _mode3AdditionalDelay);
  }

  int getRightOutput() {
    return getOutputAt(outR + _processDelay + _mode3AdditionalDelay);
  }

  void setOutputPositions(int useOutL, int useOutR) {
    outL = useOutL;
    outR = useOutR;
  }
}

// Port of BReverbModelImpl<IntSample>.
class _BReverbModelImpl extends BReverbModel {
  List<_AllpassFilter>? allpasses;
  List<_CombFilter>? combs;

  final _BReverbSettings currentSettings;
  final bool tapDelayMode;
  int dryAmp = 0;
  int wetLevel = 0;

  _BReverbModelImpl(ReverbMode mode, bool mt32CompatibleModel)
    : currentSettings = mt32CompatibleModel
          ? _getMT32Settings(mode)
          : _getCM32LSettings(mode),
      tapDelayMode = mode == ReverbMode.tapDelay;

  @override
  bool isOpen() {
    return combs != null;
  }

  @override
  void open() {
    if (isOpen()) return;
    if (currentSettings.numberOfAllpasses > 0) {
      allpasses = [
        for (var i = 0; i < currentSettings.numberOfAllpasses; i++)
          _AllpassFilter(currentSettings.allpassSizes![i]),
      ];
    }
    if (tapDelayMode) {
      combs = [
        _TapDelayCombFilter(
          currentSettings.combSizes[0],
          currentSettings.filterFactors[0],
        ),
      ];
    } else {
      combs = [
        _DelayWithLowPassFilter(
          currentSettings.combSizes[0],
          currentSettings.filterFactors[0],
          currentSettings.lpfAmp,
        ),
        for (var i = 1; i < currentSettings.numberOfCombs; i++)
          _CombFilter(
            currentSettings.combSizes[i],
            currentSettings.filterFactors[i],
          ),
      ];
    }
    mute();
  }

  @override
  void close() {
    allpasses = null;
    combs = null;
  }

  @override
  void mute() {
    if (allpasses != null) {
      for (final filter in allpasses!) {
        filter.mute();
      }
    }
    if (combs != null) {
      for (final filter in combs!) {
        filter.mute();
      }
    }
  }

  @override
  void setParameters(int time, int level) {
    if (!isOpen()) return;
    level &= 7;
    time &= 7;
    if (tapDelayMode) {
      final comb = combs![0] as _TapDelayCombFilter;
      comb.setOutputPositions(
        currentSettings.outLPositions[time],
        currentSettings.outRPositions[time & 7],
      );
      comb.setFeedbackFactor(
        currentSettings.feedbackFactors[((level < 3) || (time < 6)) ? 0 : 1],
      );
    } else {
      for (var i = 1; i < currentSettings.numberOfCombs; i++) {
        combs![i].setFeedbackFactor(
          currentSettings.feedbackFactors[(i << 3) + time],
        );
      }
    }
    if (time == 0 && level == 0) {
      dryAmp = wetLevel = 0;
    } else {
      if (tapDelayMode && ((time == 0) || (time == 1 && level == 1))) {
        // Looks like MT-32 implementation has some minor quirks in
        // this mode: for odd level values, the output level changes
        // sometimes depending on the time value which doesn't seem
        // right.
        dryAmp = currentSettings.dryAmps[level + 8];
      } else {
        dryAmp = currentSettings.dryAmps[level];
      }
      wetLevel = currentSettings.wetLevels[level];
    }
  }

  @override
  bool isActive() {
    if (!isOpen()) return false;
    if (allpasses != null) {
      for (final filter in allpasses!) {
        if (!filter.isEmpty()) return true;
      }
    }
    for (final filter in combs!) {
      if (!filter.isEmpty()) return true;
    }
    return false;
  }

  @override
  bool isMT32Compatible(ReverbMode mode) {
    return identical(currentSettings, _getMT32Settings(mode));
  }

  // Port of produceOutput<IntSampleEx> for the IntSample path.
  void _produceOutput(
    Int16List inLeft,
    Int16List inRight,
    Int16List outLeft,
    Int16List outRight,
    int numSamples,
  ) {
    if (!isOpen()) {
      // Synth::muteSampleBuffer on both outputs.
      for (var i = 0; i < numSamples; i++) {
        outLeft[i] = 0;
        outRight[i] = 0;
      }
      return;
    }

    var inL = 0;
    var inR = 0;
    var outL = 0;
    var outR = 0;
    var remaining = numSamples;
    while ((remaining--) > 0) {
      int dry;

      if (tapDelayMode) {
        dry = _i16(_halveSample(inLeft[inL++]) + _halveSample(inRight[inR++]));
      } else {
        dry = _i16(
          _quarterSample(inLeft[inL++]) + _quarterSample(inRight[inR++]),
        );
      }

      // Looks like dryAmp doesn't change in MT-32 but it does in
      // CM-32L / LAPC-I. addDCBias is the identity for IntSample.
      dry = _weirdMul(dry, dryAmp, 0xFF);

      if (tapDelayMode) {
        final comb = combs![0] as _TapDelayCombFilter;
        comb.process(dry);
        outLeft[outL++] = _weirdMul(comb.getLeftOutput(), wetLevel, 0xFF);
        outRight[outR++] = _weirdMul(comb.getRightOutput(), wetLevel, 0xFF);
      } else {
        final entranceDelay = combs![0] as _DelayWithLowPassFilter;
        // If the output position is equal to the comb size, get it
        // now in order not to loose it
        var link = entranceDelay.getOutputAt(currentSettings.combSizes[0] - 1);

        // Entrance LPF. Note, comb.process() differs a bit here.
        entranceDelay.process(dry);

        // addAllpassNoise is the identity under non-precise mode.
        link = allpasses![0].process(link);
        link = allpasses![1].process(link);
        link = allpasses![2].process(link);

        // If the output position is equal to the comb size, get it
        // now in order not to loose it
        final outL1 = combs![1].getOutputAt(
          currentSettings.outLPositions[0] - 1,
        );

        combs![1].process(link);
        combs![2].process(link);
        combs![3].process(link);

        final outL2 = combs![2].getOutputAt(currentSettings.outLPositions[1]);
        final outL3 = combs![3].getOutputAt(currentSettings.outLPositions[2]);
        final outSampleL = _mixCombs(outL1, outL2, outL3);
        outLeft[outL++] = _weirdMul(outSampleL, wetLevel, 0xFF);

        final outR1 = combs![1].getOutputAt(currentSettings.outRPositions[0]);
        final outR2 = combs![2].getOutputAt(currentSettings.outRPositions[1]);
        final outR3 = combs![3].getOutputAt(currentSettings.outRPositions[2]);
        final outSampleR = _mixCombs(outR1, outR2, outR3);
        outRight[outR++] = _weirdMul(outSampleR, wetLevel, 0xFF);
      } // if (tapDelayMode)
    } // while ((numSamples--) > 0)
  }

  @override
  bool process(
    Int16List inLeft,
    Int16List inRight,
    Int16List outLeft,
    Int16List outRight,
    int numSamples,
  ) {
    _produceOutput(inLeft, inRight, outLeft, outRight, numSamples);
    return true;
  }

  @override
  bool processFloat(
    Float32List inLeft,
    Float32List inRight,
    Float32List outLeft,
    Float32List outRight,
    int numSamples,
  ) {
    // Upstream mismatched-renderer overload returns false.
    return false;
  }
}

// Port of RingBuffer<FloatSample>. The internal buffer is Float64List
// (double math, no per-operation binary32 rounding; see file header).
class _RingBufferFloat {
  final Float64List buffer;
  final int size;
  int index = 0;

  _RingBufferFloat(this.size) : buffer = Float64List(size);

  double next() {
    if (++index >= size) {
      index = 0;
    }
    return buffer[index];
  }

  bool isEmpty() {
    // FloatSample specialization: sampleValueThreshold() == 0.001.
    for (var i = 0; i < size; i++) {
      final v = buffer[i];
      if (v < -0.001 || v > 0.001) return false;
    }
    return true;
  }

  void mute() {
    buffer.fillRange(0, size, 0.0);
  }
}

// Port of AllpassFilter<FloatSample>.
class _AllpassFilterFloat extends _RingBufferFloat {
  _AllpassFilterFloat(super.size);

  // This model corresponds to the allpass filter implementation of
  // the real CM-32L device found from sample analysis.
  double process(double input) {
    final bufferOut = next();

    // store input - feedback / 2
    buffer[index] = input - _halveSampleFloat(bufferOut);

    // return buffer output + feedforward / 2
    return bufferOut + _halveSampleFloat(buffer[index]);
  }
}

// Port of CombFilter<FloatSample>.
class _CombFilterFloat extends _RingBufferFloat {
  final int filterFactor;
  int feedbackFactor = 0;

  _CombFilterFloat(super.size, this.filterFactor);

  // This model corresponds to the comb filter implementation of the
  // real CM-32L device.
  void process(double input) {
    // the previously stored value
    final last = buffer[index];

    // prepare input + feedback
    final filterIn = input + _weirdMulFloat(next(), feedbackFactor);

    // store input + feedback processed by a low-pass filter
    buffer[index] = _weirdMulFloat(last, filterFactor) - filterIn;
  }

  double getOutputAt(int outIndex) {
    return buffer[(size + index - outIndex) % size];
  }

  void setFeedbackFactor(int useFeedbackFactor) {
    feedbackFactor = useFeedbackFactor;
  }
}

// Port of DelayWithLowPassFilter<FloatSample>.
class _DelayWithLowPassFilterFloat extends _CombFilterFloat {
  int amp;

  _DelayWithLowPassFilterFloat(super.size, super.filterFactor, this.amp);

  @override
  void process(double input) {
    // the previously stored value
    final last = buffer[index];

    // move to the next index
    next();

    // low-pass filter process
    final lpfOut = _weirdMulFloat(last, filterFactor) + input;

    // store lpfOut multiplied by LPF amp factor
    buffer[index] = _weirdMulFloat(lpfOut, amp);
  }
}

// Port of TapDelayCombFilter<FloatSample>.
class _TapDelayCombFilterFloat extends _CombFilterFloat {
  int outL = 0;
  int outR = 0;

  _TapDelayCombFilterFloat(super.size, super.filterFactor);

  @override
  void process(double input) {
    // the previously stored value
    final last = buffer[index];

    // move to the next index
    next();

    // prepare input + feedback
    // Actually, the size of the filter varies with the TIME
    // parameter, the feedback sample is taken from the position just
    // below the right output.
    final filterIn =
        input +
        _weirdMulFloat(getOutputAt(outR + _mode3FeedbackDelay), feedbackFactor);

    // store input + feedback processed by a low-pass filter
    buffer[index] = _weirdMulFloat(last, filterFactor) - filterIn;
  }

  double getLeftOutput() {
    return getOutputAt(outL + _processDelay + _mode3AdditionalDelay);
  }

  double getRightOutput() {
    return getOutputAt(outR + _processDelay + _mode3AdditionalDelay);
  }

  void setOutputPositions(int useOutL, int useOutR) {
    outL = useOutL;
    outR = useOutR;
  }
}

// Port of BReverbModelImpl<FloatSample>. Shares the settings tables
// with the IntSample implementation; only the sample arithmetic,
// ring buffers and the process entry point differ.
class _BReverbModelFloatImpl extends BReverbModel {
  List<_AllpassFilterFloat>? allpasses;
  List<_CombFilterFloat>? combs;

  final _BReverbSettings currentSettings;
  final bool tapDelayMode;
  int dryAmp = 0;
  int wetLevel = 0;

  _BReverbModelFloatImpl(ReverbMode mode, bool mt32CompatibleModel)
    : currentSettings = mt32CompatibleModel
          ? _getMT32Settings(mode)
          : _getCM32LSettings(mode),
      tapDelayMode = mode == ReverbMode.tapDelay;

  @override
  bool isOpen() {
    return combs != null;
  }

  @override
  void open() {
    if (isOpen()) return;
    if (currentSettings.numberOfAllpasses > 0) {
      allpasses = [
        for (var i = 0; i < currentSettings.numberOfAllpasses; i++)
          _AllpassFilterFloat(currentSettings.allpassSizes![i]),
      ];
    }
    if (tapDelayMode) {
      combs = [
        _TapDelayCombFilterFloat(
          currentSettings.combSizes[0],
          currentSettings.filterFactors[0],
        ),
      ];
    } else {
      combs = [
        _DelayWithLowPassFilterFloat(
          currentSettings.combSizes[0],
          currentSettings.filterFactors[0],
          currentSettings.lpfAmp,
        ),
        for (var i = 1; i < currentSettings.numberOfCombs; i++)
          _CombFilterFloat(
            currentSettings.combSizes[i],
            currentSettings.filterFactors[i],
          ),
      ];
    }
    mute();
  }

  @override
  void close() {
    allpasses = null;
    combs = null;
  }

  @override
  void mute() {
    if (allpasses != null) {
      for (final filter in allpasses!) {
        filter.mute();
      }
    }
    if (combs != null) {
      for (final filter in combs!) {
        filter.mute();
      }
    }
  }

  @override
  void setParameters(int time, int level) {
    if (!isOpen()) return;
    level &= 7;
    time &= 7;
    if (tapDelayMode) {
      final comb = combs![0] as _TapDelayCombFilterFloat;
      comb.setOutputPositions(
        currentSettings.outLPositions[time],
        currentSettings.outRPositions[time & 7],
      );
      comb.setFeedbackFactor(
        currentSettings.feedbackFactors[((level < 3) || (time < 6)) ? 0 : 1],
      );
    } else {
      for (var i = 1; i < currentSettings.numberOfCombs; i++) {
        combs![i].setFeedbackFactor(
          currentSettings.feedbackFactors[(i << 3) + time],
        );
      }
    }
    if (time == 0 && level == 0) {
      dryAmp = wetLevel = 0;
    } else {
      if (tapDelayMode && ((time == 0) || (time == 1 && level == 1))) {
        // Looks like MT-32 implementation has some minor quirks in
        // this mode: for odd level values, the output level changes
        // sometimes depending on the time value which doesn't seem
        // right.
        dryAmp = currentSettings.dryAmps[level + 8];
      } else {
        dryAmp = currentSettings.dryAmps[level];
      }
      wetLevel = currentSettings.wetLevels[level];
    }
  }

  @override
  bool isActive() {
    if (!isOpen()) return false;
    if (allpasses != null) {
      for (final filter in allpasses!) {
        if (!filter.isEmpty()) return true;
      }
    }
    for (final filter in combs!) {
      if (!filter.isEmpty()) return true;
    }
    return false;
  }

  @override
  bool isMT32Compatible(ReverbMode mode) {
    return identical(currentSettings, _getMT32Settings(mode));
  }

  // Port of produceOutput<FloatSample> for the FloatSample path.
  void _produceOutputFloat(
    Float32List inLeft,
    Float32List inRight,
    Float32List outLeft,
    Float32List outRight,
    int numSamples,
  ) {
    if (!isOpen()) {
      // Synth::muteSampleBuffer on both outputs.
      for (var i = 0; i < numSamples; i++) {
        outLeft[i] = 0.0;
        outRight[i] = 0.0;
      }
      return;
    }

    var inL = 0;
    var inR = 0;
    var outL = 0;
    var outR = 0;
    var remaining = numSamples;
    while ((remaining--) > 0) {
      double dry;

      if (tapDelayMode) {
        dry =
            _halveSampleFloat(inLeft[inL++]) +
            _halveSampleFloat(inRight[inR++]);
      } else {
        dry =
            _quarterSampleFloat(inLeft[inL++]) +
            _quarterSampleFloat(inRight[inR++]);
      }

      // Looks like dryAmp doesn't change in MT-32 but it does in
      // CM-32L / LAPC-I.
      dry = _weirdMulFloat(_addDCBiasFloat(dry), dryAmp);

      if (tapDelayMode) {
        final comb = combs![0] as _TapDelayCombFilterFloat;
        comb.process(dry);
        outLeft[outL++] = _clipSampleExFloat(
          _weirdMulFloat(comb.getLeftOutput(), wetLevel),
        );
        outRight[outR++] = _clipSampleExFloat(
          _weirdMulFloat(comb.getRightOutput(), wetLevel),
        );
      } else {
        final entranceDelay = combs![0] as _DelayWithLowPassFilterFloat;
        // If the output position is equal to the comb size, get it
        // now in order not to loose it
        var link = entranceDelay.getOutputAt(currentSettings.combSizes[0] - 1);

        // Entrance LPF. Note, comb.process() differs a bit here.
        entranceDelay.process(dry);

        link = allpasses![0].process(_addAllpassNoiseFloat(link));
        link = allpasses![1].process(link);
        link = allpasses![2].process(link);

        // If the output position is equal to the comb size, get it
        // now in order not to loose it
        final outL1 = combs![1].getOutputAt(
          currentSettings.outLPositions[0] - 1,
        );

        combs![1].process(link);
        combs![2].process(link);
        combs![3].process(link);

        final outL2 = combs![2].getOutputAt(currentSettings.outLPositions[1]);
        final outL3 = combs![3].getOutputAt(currentSettings.outLPositions[2]);
        final outSampleL = _mixCombsFloat(outL1, outL2, outL3);
        outLeft[outL++] = _weirdMulFloat(outSampleL, wetLevel);

        final outR1 = combs![1].getOutputAt(currentSettings.outRPositions[0]);
        final outR2 = combs![2].getOutputAt(currentSettings.outRPositions[1]);
        final outR3 = combs![3].getOutputAt(currentSettings.outRPositions[2]);
        final outSampleR = _mixCombsFloat(outR1, outR2, outR3);
        outRight[outR++] = _weirdMulFloat(outSampleR, wetLevel);
      } // if (tapDelayMode)
    } // while ((numSamples--) > 0)
  }

  @override
  bool process(
    Int16List inLeft,
    Int16List inRight,
    Int16List outLeft,
    Int16List outRight,
    int numSamples,
  ) {
    // Upstream mismatched-renderer overload returns false.
    return false;
  }

  @override
  bool processFloat(
    Float32List inLeft,
    Float32List inRight,
    Float32List outLeft,
    Float32List outRight,
    int numSamples,
  ) {
    _produceOutputFloat(inLeft, inRight, outLeft, outRight, numSamples);
    return true;
  }
}
