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
// Pure-Dart port of Partial.h / Partial.cpp from munt libmt32emu 2.8.4.
//
// The renderer is selected at construction from
// SynthContext.getSelectedRendererType() (upstream floatMode):
// bit16s uses [LA32IntPartialPair], float uses
// [LA32FloatPartialPair]. printDebug is omitted (monitor macros are 0).

import 'dart:typed_data';

import 'enumerations.dart';
import 'la32_float_wave_generator.dart';
import 'la32_ramp.dart';
import 'la32_wave_generator.dart';
import 'partial_context.dart';
import 'poly.dart';
import 'structures.dart';
import 'tables.dart';
import 'tva.dart';
import 'tvf.dart';
import 'tvp.dart';

const List<int> _panNumeratorMaster = [
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  2,
  3,
  4,
  5,
  6,
  7,
]; // PAN_NUMERATOR_MASTER (Bit8u upstream)
const List<int> _panNumeratorSlave = [
  0,
  1,
  2,
  3,
  4,
  5,
  6,
  7,
  7,
  7,
  7,
  7,
  7,
  7,
  7,
]; // PAN_NUMERATOR_SLAVE (Bit8u upstream)

const int _maxCutoffValue = 240 << 18; // MAX_CUTOFF_VALUE (Bit32u upstream)

// We assume the pan is applied using the same 13-bit multiplier circuit that is also used for ring modulation
// because of the observed sample overflow, so the panSetting values are likely mapped in a similar way via a LUT.
// FIXME: Sample analysis suggests that the use of panSetting is linear, but there are some quirks that still need to be resolved.
int _getPanFactor(int panSetting) {
  return _panFactors[panSetting];
}

// Bit32s values upstream (PAN_FACTORS is Bit32s[]).
final List<int> _panFactors = _buildPanFactors();

List<int> _buildPanFactors() {
  const panFactorsCount = 15;
  final panFactors = List<int>.filled(panFactorsCount, 0);
  for (var i = 1; i < panFactorsCount; i++) {
    // Bit32s(...) truncation of the double expression upstream.
    panFactors[i] = (0.5 + i * 8192.0 / (panFactorsCount - 1)).toInt().toSigned(
      32,
    );
  }
  return panFactors;
}

// Port of Synth::clipSampleEx(Bit32s) from Synth.h: clamp the Bit32s
// sampleEx to [-32768, 32767]. Kept private to this file; the full
// Synth port will supersede it.
int _clipSampleEx(int sampleEx) {
  // Bit32s upstream: Dart int is 64-bit, so reinterpret as signed 32.
  final value = sampleEx.toSigned(32);
  return ((-0x8000 <= value) && (value <= 0x7FFF))
      ? value
      : (value >> 31) ^ 0x7FFF;
}

// A partial represents one of up to four waveform generators currently playing within a poly.
class Partial implements PartialContext {
  final SynthContext _synth;
  final int _partialIndex; // Index of this Partial in the global partial table
  // Number of the sample currently being rendered by produceOutput(), or 0 if no run is in progress
  // This is only kept available for debugging purposes.
  int _sampleNum = 0; // Bit32u upstream.

  // Actually, LA-32 receives only 3 bits as a pan setting, but we abuse these to emulate
  // the inverted partial mixing as well. Also we double the values (making them correspond
  // to the panpot range) to enable NicePanning mode, with respect to MoK.
  int _leftPanValue = 0; // Bit32s upstream.
  int _rightPanValue = 0; // Bit32s upstream.

  int _ownerPart = -1; // -1 if unassigned
  int _mixType = 0;
  int _structurePosition = 0; // 0 or 1 of a structure pair

  // Only used for PCM partials
  int _pcmNum = 0;
  PCMWaveEntry? _pcmWave;

  // Final pulse width value, with velfollow applied, matching what is sent to the LA32.
  // Range: 0-255
  int _pulseWidthVal = 0;

  Poly? _poly;
  Partial? _pair;

  late TVA _tva;
  late TVP _tvp;
  late TVF _tvf;

  final LA32Ramp _ampRamp = LA32Ramp();
  final LA32Ramp _cutoffModifierRamp = LA32Ramp();

  // TODO: This should be owned by PartialPair
  // Upstream selects the pair by RendererType at construction; the
  // unselected pair is kept null/unused so the int path is unchanged.
  final bool _floatMode;
  final LA32IntPartialPair _la32Pair = LA32IntPartialPair();
  final LA32FloatPartialPair? _la32FloatPair;

  PatchCache? _patchCache;
  // cachebackup owns its srcPartial buffer (see constructor initializer).
  final PatchCache _cachebackup = PatchCache(
    srcPartial: PartialParam(Uint8List(PartialParam.size), 0),
  );

  // We keep these copies to avoid dependent computations until the values change.
  int _currentAmpRampValue = 0; // Bit32u upstream.
  int _currentPitch = 0; // Bit16u upstream.
  int _currentCutoffModifier = 0; // Bit32u upstream.

  bool alreadyOutputed = false;

  static Uint8List? _pulseWidth100To255;
  static bool _tablesInitialized = false;

  static void _initTables() {
    final tables = Tables.instance;
    _pulseWidth100To255 = tables.pulseWidth100To255;
    LA32IntPartialPair.initTables(tables);
    LA32FloatPartialPair.initTables(tables);
    LA32Ramp.initTables(tables);
    TVA.initTables(tables);
    TVF.initTables(tables);
  }

  static void _ensureTables() {
    if (!_tablesInitialized) {
      _initTables();
      _tablesInitialized = true;
    }
  }

  Partial(SynthContext synth, int partialIndex)
    : _synth = synth,
      _partialIndex = partialIndex,
      _floatMode = synth.getSelectedRendererType() == RendererType.float,
      _la32FloatPair = synth.getSelectedRendererType() == RendererType.float
          ? LA32FloatPartialPair()
          : null {
    _ensureTables();
    // Initialisation of tva, tvp and tvf uses 'this' pointer
    // and thus should not be in the initializer list to avoid a compiler warning
    _tva = TVA(this, _ampRamp);
    _tvp = TVP(this);
    _tvf = TVF(this, _cutoffModifierRamp);
  }

  // Only used for debugging purposes
  int debugGetPartialNum() {
    return _partialIndex;
  }

  // Only used for debugging purposes
  // Bit32u upstream; _sampleNum is kept in 0..2^32-1 by the loop below.
  int debugGetSampleNum() {
    return _sampleNum;
  }

  int getOwnerPart() {
    return _ownerPart;
  }

  // Upstream returns `const Poly*` (nullable). PartialContext declares
  // a non-nullable PolyContext return, so a nullable override does not
  // compile in Dart; this returns the assigned poly and throws if no
  // partial has been started yet (upstream callers in TVA/TVP/TVF
  // dereference the poly the same way). Flagged for the lead: making
  // PartialContext.getPoly() nullable would restore upstream semantics.
  @override
  Poly getPoly() {
    return _poly!;
  }

  bool isActive() {
    return _ownerPart > -1;
  }

  void activate(int part) {
    // This just marks the partial as being assigned to a part
    _ownerPart = part;
  }

  void deactivate() {
    if (!isActive()) {
      return;
    }
    _ownerPart = -1;
    _synth.partialManager.partialDeactivated(_partialIndex);
    if (_poly != null) {
      _poly!.partialDeactivated(this);
    }
    if (isRingModulatingSlave()) {
      if (_floatMode) {
        _pair!._la32FloatPair!.deactivate(PairType.slave);
      } else {
        _pair!._la32Pair.deactivate(PairType.slave);
      }
    } else {
      if (_floatMode) {
        _la32FloatPair!.deactivate(PairType.master);
      } else {
        _la32Pair.deactivate(PairType.master);
      }
      if (hasRingModulatingSlave()) {
        _pair!.deactivate();
        _pair = null;
      }
    }
    if (_pair != null) {
      _pair!._pair = null;
    }
  }

  void startPartial(
    PartContext part,
    Poly usePoly,
    PatchCache usePatchCache,
    RhythmTemp? rhythmTemp,
    Partial? pairPartial,
  ) {
    _patchCache = usePatchCache;
    _poly = usePoly;
    _mixType = _patchCache!.structureMix;
    _structurePosition = _patchCache!.structurePosition;

    // Bit8u upstream; panpot accessors return bytes (0-14).
    var panSetting = rhythmTemp != null
        ? rhythmTemp.panpot
        : part.getPatchTemp().panpot;
    if (_mixType == 3) {
      if (_structurePosition == 0) {
        panSetting = _panNumeratorMaster[panSetting] << 1;
      } else {
        panSetting = _panNumeratorSlave[panSetting] << 1;
      }
      // Do a normal mix independent of any pair partial.
      _mixType = 0;
      pairPartial = null;
    } else if (!_synth.isNicePanningEnabled()) {
      // Mok wanted an option for smoother panning, and we love Mok.
      // CONFIRMED by Mok: exactly bytes like this (right shifted) are sent to the LA32.
      panSetting &= 0x0E;
    }

    _leftPanValue = _synth.reversedStereoEnabled ? 14 - panSetting : panSetting;
    _rightPanValue = 14 - _leftPanValue;

    // Upstream applies getPanFactor() only when not in floatMode;
    // the float path keeps the 0..14 pan values and divides by 14.
    if (!_floatMode) {
      _leftPanValue = _getPanFactor(_leftPanValue);
      _rightPanValue = _getPanFactor(_rightPanValue);
    }

    // SEMI-CONFIRMED: From sample analysis:
    // Found that timbres with 3 or 4 partials (i.e. one using two partial pairs) are mixed in two different ways.
    // Either partial pairs are added or subtracted, it depends on how the partial pairs are allocated.
    // It seems that partials are grouped into quarters and if the partial pairs are allocated in different quarters the subtraction happens.
    // Though, this matters little for the majority of timbres, it becomes crucial for timbres which contain several partials that sound very close.
    // In this case that timbre can sound totally different depending on the way it is mixed up.
    // Most easily this effect can be displayed with the help of a special timbre consisting of several identical square wave partials (3 or 4).
    // Say, it is 3-partial timbre. Just play any two notes simultaneously and the polys very probably are mixed differently.
    // Moreover, the partial allocator retains the last partial assignment it did and all the subsequent notes will sound the same as the last released one.
    // The situation is better with 4-partial timbres since then a whole quarter is assigned for each poly. However, if a 3-partial timbre broke the normal
    // whole-quarter assignment or after some partials got aborted, even 4-partial timbres can be found sounding differently.
    // This behaviour is also confirmed with two more special timbres: one with identical sawtooth partials, and one with PCM wave 02.
    // For my personal taste, this behaviour rather enriches the sounding and should be emulated.
    if (!_synth.isNicePartialMixingEnabled() && (_partialIndex & 4) != 0) {
      _leftPanValue = -_leftPanValue;
      _rightPanValue = -_rightPanValue;
    }

    if (_patchCache!.pcmPartial) {
      _pcmNum = _patchCache!.pcm;
      if (_synth.controlROMMap.pcmCount > 128) {
        // CM-32L, etc. support two "banks" of PCMs, selectable by waveform type parameter.
        if (_patchCache!.waveform > 1) {
          _pcmNum += 128;
        }
      }
      _pcmWave = _synth.pcmWaves[_pcmNum];
    } else {
      _pcmWave = null;
    }

    // CONFIRMED: pulseWidthVal calculation is based on information from Mok
    // Bit8u pulseWidth indexes pulseWidth100To255 (101 entries) upstream.
    _pulseWidthVal =
        (usePoly.getVelocity() - 64) *
            (_patchCache!.srcPartial.wg.pulseWidthVeloSensitivity - 7) +
        _pulseWidth100To255![_patchCache!.srcPartial.wg.pulseWidth];
    if (_pulseWidthVal < 0) {
      _pulseWidthVal = 0;
    } else if (_pulseWidthVal > 255) {
      _pulseWidthVal = 255;
    }

    _pair = pairPartial;
    alreadyOutputed = false;
    _tva.reset(part, _patchCache!.partialParam!, rhythmTemp);
    _tvp.reset(part, _patchCache!.partialParam!);
    _tvf.reset(_patchCache!.partialParam!, _tvp.getBasePitch());

    if (_floatMode) {
      PairType pairType;
      LA32FloatPartialPair useLA32Pair;
      if (isRingModulatingSlave()) {
        pairType = PairType.slave;
        useLA32Pair = _pair!._la32FloatPair!;
      } else {
        pairType = PairType.master;
        _la32FloatPair!.init(hasRingModulatingSlave(), _mixType == 1);
        useLA32Pair = _la32FloatPair;
      }
      if (isPCM()) {
        useLA32Pair.initPCM(
          pairType,
          _synth.pcmROMData,
          _pcmWave!.addr,
          _pcmWave!.len,
          _pcmWave!.loop,
        );
      } else {
        useLA32Pair.initSynth(
          pairType,
          (_patchCache!.waveform & 1) != 0,
          _pulseWidthVal,
          _patchCache!.srcPartial.tvf.resonance + 1,
        );
      }
      // Ensure that the first update always fires by setting the sentinels.
      _currentAmpRampValue = _currentCutoffModifier = 0xFFFFFFFF;
      _currentPitch = _currentAmpRampValue & 0xFFFF;
      if (!hasRingModulatingSlave()) {
        _la32FloatPair!.deactivate(PairType.slave);
      }
    } else {
      PairType pairType;
      LA32IntPartialPair useLA32Pair;
      if (isRingModulatingSlave()) {
        pairType = PairType.slave;
        useLA32Pair = _pair!._la32Pair;
      } else {
        pairType = PairType.master;
        _la32Pair.init(hasRingModulatingSlave(), _mixType == 1);
        useLA32Pair = _la32Pair;
      }
      if (isPCM()) {
        useLA32Pair.initPCM(
          pairType,
          _synth.pcmROMData,
          _pcmWave!.addr,
          _pcmWave!.len,
          _pcmWave!.loop,
        );
      } else {
        useLA32Pair.initSynth(
          pairType,
          (_patchCache!.waveform & 1) != 0,
          _pulseWidthVal,
          _patchCache!.srcPartial.tvf.resonance + 1,
        );
      }
      // Ensure that the first update always fires by setting the sentinels.
      // The ramp values never exceed MAX_CURRENT. The pitch is clamped down to 59392.
      // Bit32u ~0 upstream for amp/cutoff; Bit16u truncation for pitch.
      _currentAmpRampValue = _currentCutoffModifier = 0xFFFFFFFF;
      _currentPitch = _currentAmpRampValue & 0xFFFF;
      if (!hasRingModulatingSlave()) {
        _la32Pair.deactivate(PairType.slave);
      }
    }
  }

  // These methods pull new values from TVA, TVP and TVF and return whether they've changed.
  bool _updateAmp() {
    final nextAmpRampValue = _ampRamp.nextValue(); // Bit32u upstream.
    if (_ampRamp.checkInterrupt()) {
      _tva.handleInterrupt();
    }
    if (_currentAmpRampValue == nextAmpRampValue) return false;
    _currentAmpRampValue = nextAmpRampValue;
    return true;
  }

  int _getAmpValue() {
    // SEMI-CONFIRMED: From sample analysis:
    // (1) Tested with a single partial playing PCM wave 77 with pitchCoarse 36 and no keyfollow, velocity follow, etc.
    // This gives results within +/- 2 at the output (before any DAC bitshifting)
    // when sustaining at levels 156 - 255 with no modifiers.
    // (2) Tested with a special square wave partial (internal capture ID tva5) at TVA envelope levels 155-255.
    // This gives deltas between -1 and 0 compared to the real output. Note that this special partial only produces
    // positive amps, so negative still needs to be explored, as well as lower levels.
    //
    // Also still partially unconfirmed is the behaviour when ramping between levels, as well as the timing.
    // TODO: The tests above were performed using the float model, to be refined
    // Bit32u subtraction upstream; mask to 32 bits because Dart int is 64-bit.
    return (67117056 - _currentAmpRampValue) & 0xFFFFFFFF;
  }

  bool _updatePitch() {
    final nextPitch = _tvp.nextPitch(); // Bit16u upstream.
    if (_currentPitch == nextPitch) return false;
    _currentPitch = nextPitch;
    return true;
  }

  bool _updateCutoff() {
    if (isPCM()) return false;
    final nextCutoffModifier = _cutoffModifierRamp
        .nextValue(); // Bit32u upstream.
    if (_cutoffModifierRamp.checkInterrupt()) {
      _tvf.handleInterrupt();
    }
    if (_currentCutoffModifier == nextCutoffModifier) return false;
    _currentCutoffModifier = nextCutoffModifier;
    return true;
  }

  int _getCutoffValue() {
    // Bit32u upstream.
    if (isPCM()) return 0;
    // Bit32u arithmetic upstream; masked for faithfulness.
    var currentCutoffValue =
        ((_tvf.getBaseCutoff() << 18) + _currentCutoffModifier) & 0xFFFFFFFF;

    // The cutoffModifier may not be supposed to be directly added to the cutoff -
    // it may for example need to be multiplied in some way.
    // The 240 cutoffVal limit was determined via sample analysis (internal Munt capture IDs: glop3, glop4).
    // More research is needed to be sure that this is correct, however.
    if (currentCutoffValue > _maxCutoffValue) return _maxCutoffValue;
    return currentCutoffValue;
  }

  bool hasRingModulatingSlave() {
    return _pair != null &&
        _structurePosition == 0 &&
        (_mixType == 1 || _mixType == 2);
  }

  @override
  bool isRingModulatingSlave() {
    return _pair != null &&
        _structurePosition == 1 &&
        (_mixType == 1 || _mixType == 2);
  }

  @override
  bool isRingModulatingNoMix() {
    return _pair != null &&
        ((_structurePosition == 1 && _mixType == 1) || _mixType == 2);
  }

  @override
  bool isPCM() {
    return _pcmWave != null;
  }

  @override
  ControlROMPCMStruct? getControlROMPCMStruct() {
    if (_pcmWave != null) {
      return _pcmWave!.controlROMPCMStruct;
    }
    return null;
  }

  @override
  SynthContext getSynth() {
    return _synth;
  }

  @override
  TVA getTVA() {
    return _tva;
  }

  void backupCache(PatchCache cache) {
    if (identical(_patchCache, cache)) {
      // Copy by value, as upstream `cachebackup = cache`: scalar
      // fields, the srcPartial bytes, and the partialParam reference.
      _cachebackup
        ..playPartial = cache.playPartial
        ..pcmPartial = cache.pcmPartial
        ..pcm = cache.pcm
        ..waveform = cache.waveform
        ..structureMix = cache.structureMix
        ..structurePosition = cache.structurePosition
        ..structurePair = cache.structurePair
        ..dirty = cache.dirty
        ..partialCount = cache.partialCount
        ..sustain = cache.sustain
        ..reverb = cache.reverb
        ..partialParam = cache.partialParam;
      final srcMem = cache.srcPartial.mem;
      final srcBase = cache.srcPartial.base;
      final dstMem = _cachebackup.srcPartial.mem;
      final dstBase = _cachebackup.srcPartial.base;
      for (var i = 0; i < PartialParam.size; i++) {
        dstMem[dstBase + i] = srcMem[srcBase + i];
      }
      _patchCache = _cachebackup;
    }
  }

  bool _canProduceOutput() {
    if (!isActive() || alreadyOutputed || isRingModulatingSlave()) {
      return false;
    }
    if (_poly == null) {
      return false;
    }
    return true;
  }

  bool _generateNextSample(LA32IntPartialPair la32PairImpl) {
    if (!_tva.isPlaying() || !la32PairImpl.isActive(PairType.master)) {
      deactivate();
      return false;
    }
    if (_updateAmp()) la32PairImpl.setAmp(PairType.master, _getAmpValue());
    if (_updatePitch()) {
      la32PairImpl.setPitch(PairType.master, _currentPitch);
    }
    if (_updateCutoff()) {
      la32PairImpl.setCutoff(PairType.master, _getCutoffValue());
    }
    la32PairImpl.generateNextSample(PairType.master);
    if (hasRingModulatingSlave()) {
      if (_pair!._updateAmp()) {
        la32PairImpl.setAmp(PairType.slave, _pair!._getAmpValue());
      }
      if (_pair!._updatePitch()) {
        la32PairImpl.setPitch(PairType.slave, _pair!._currentPitch);
      }
      if (_pair!._updateCutoff()) {
        la32PairImpl.setCutoff(PairType.slave, _pair!._getCutoffValue());
      }
      la32PairImpl.generateNextSample(PairType.slave);
      if (!_pair!._tva.isPlaying() || !la32PairImpl.isActive(PairType.slave)) {
        _pair!.deactivate();
        if (_mixType == 2) {
          deactivate();
          return false;
        }
      }
    }
    return true;
  }

  void _produceAndMixSample(
    Int16List leftBuf,
    Int16List rightBuf,
    int index,
    LA32IntPartialPair la32IntPair,
  ) {
    final sample = la32IntPair.nextOutSample(); // Bit16s upstream.

    // FIXME: LA32 may produce distorted sound in case if the absolute value of maximal amplitude of the input exceeds 8191
    // when the panning value is non-zero. Most probably the distortion occurs in the same way it does with ring modulation,
    // and it seems to be caused by limited precision of the common multiplication circuit.
    // From analysis of this overflow, it is obvious that the right channel output is actually found
    // by subtraction of the left channel output from the input.
    // Though, it is unknown whether this overflow is exploited somewhere.

    // IntSampleEx (Bit32s) upstream: arithmetic >>13 on the Bit32s
    // product, then Bit32s addition of the buffered sample.
    final leftOut = (((sample * _leftPanValue) >> 13) + leftBuf[index])
        .toSigned(32);
    final rightOut = (((sample * _rightPanValue) >> 13) + rightBuf[index])
        .toSigned(32);
    leftBuf[index] = _clipSampleEx(leftOut);
    rightBuf[index] = _clipSampleEx(rightOut);
  }

  bool _doProduceOutput(
    Int16List leftBuf,
    Int16List rightBuf,
    int length,
    LA32IntPartialPair la32PairImpl,
  ) {
    if (!_canProduceOutput()) return false;
    alreadyOutputed = true;

    // Bit32u length/sampleNum upstream; length is a frame count here.
    for (_sampleNum = 0; _sampleNum < length; _sampleNum++) {
      if (!_generateNextSample(la32PairImpl)) break;
      _produceAndMixSample(leftBuf, rightBuf, _sampleNum, la32PairImpl);
    }
    _sampleNum = 0;
    return true;
  }

  bool _generateNextSampleFloat(LA32FloatPartialPair la32PairImpl) {
    if (!_tva.isPlaying() || !la32PairImpl.isActive(PairType.master)) {
      deactivate();
      return false;
    }
    if (_updateAmp()) la32PairImpl.setAmp(PairType.master, _getAmpValue());
    if (_updatePitch()) {
      la32PairImpl.setPitch(PairType.master, _currentPitch);
    }
    if (_updateCutoff()) {
      la32PairImpl.setCutoff(PairType.master, _getCutoffValue());
    }
    la32PairImpl.generateNextSample(PairType.master);
    if (hasRingModulatingSlave()) {
      if (_pair!._updateAmp()) {
        la32PairImpl.setAmp(PairType.slave, _pair!._getAmpValue());
      }
      if (_pair!._updatePitch()) {
        la32PairImpl.setPitch(PairType.slave, _pair!._currentPitch);
      }
      if (_pair!._updateCutoff()) {
        la32PairImpl.setCutoff(PairType.slave, _pair!._getCutoffValue());
      }
      la32PairImpl.generateNextSample(PairType.slave);
      if (!_pair!._tva.isPlaying() || !la32PairImpl.isActive(PairType.slave)) {
        _pair!.deactivate();
        if (_mixType == 2) {
          deactivate();
          return false;
        }
      }
    }
    return true;
  }

  void _produceAndMixSampleFloat(
    Float32List leftBuf,
    Float32List rightBuf,
    int index,
    LA32FloatPartialPair la32FloatPair,
  ) {
    final sample = la32FloatPair.nextOutSample();
    leftBuf[index] += sample * _leftPanValue / 14.0;
    rightBuf[index] += sample * _rightPanValue / 14.0;
  }

  bool _doProduceOutputFloat(
    Float32List leftBuf,
    Float32List rightBuf,
    int length,
    LA32FloatPartialPair la32PairImpl,
  ) {
    if (!_canProduceOutput()) return false;
    alreadyOutputed = true;
    for (_sampleNum = 0; _sampleNum < length; _sampleNum++) {
      if (!_generateNextSampleFloat(la32PairImpl)) break;
      _produceAndMixSampleFloat(leftBuf, rightBuf, _sampleNum, la32PairImpl);
    }
    _sampleNum = 0;
    return true;
  }

  // Returns true only if data written to buffer
  // These functions produce processed stereo samples
  // made from combining this single partial with its pair, if it has one.
  bool produceOutput(Int16List leftBuf, Int16List rightBuf, int length) {
    if (_floatMode) return false;
    return _doProduceOutput(leftBuf, rightBuf, length, _la32Pair);
  }

  /// Float counterpart of [produceOutput] (upstream float overload).
  bool produceOutputFloat(
    Float32List leftBuf,
    Float32List rightBuf,
    int length,
  ) {
    if (!_floatMode) return false;
    return _doProduceOutputFloat(leftBuf, rightBuf, length, _la32FloatPair!);
  }

  bool shouldReverb() {
    if (!isActive()) {
      return false;
    }
    return _patchCache!.reverb;
  }

  void startAbort() {
    // This is called when the partial manager needs to terminate partials for re-use by a new Poly.
    _tva.startAbort();
  }

  void startDecayAll() {
    _tva.startDecay();
    _tvp.startDecay();
    _tvf.startDecay();
  }
}
