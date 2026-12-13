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
// Pure-Dart port of TVA.h / TVA.cpp from munt libmt32emu 2.8.4.
//
// This class emulates the calculations performed by the 8095
// microcontroller in order to configure the LA-32's amplitude ramp for
// a single partial at each stage of its TVA envelope.

import 'dart:typed_data';

import 'la32_ramp.dart';
import 'partial_context.dart';
import 'structures.dart';
import 'tables.dart';

// Note that when entering nextPhase(), newPhase is set to phase + 1, and
// the descriptions/names below refer to newPhase's value.

// In this phase, the base amp (as calculated in calcBasicAmp()) is
// targeted with an instant time. This phase is entered by reset() only
// if time[0] != 0.
const int tvaPhaseBasic = 0;

// In this phase, level[0] is targeted within time[0], and velocity
// potentially affects time.
const int tvaPhaseAttack = 1;

// In this phase, level[1] is targeted within time[1].
const int tvaPhase2 = 2;

// In this phase, level[2] is targeted within time[2].
const int tvaPhase3 = 3;

// In this phase, level[3] is targeted within time[3].
const int tvaPhase4 = 4;

// In this phase, immediately goes to PHASE_RELEASE unless the poly is
// set to sustain. Aborts the partial if level[3] is 0. Otherwise
// level[3] is continued, no phase change will occur until some
// external influence (like pedal release).
const int tvaPhaseSustain = 5;

// In this phase, 0 is targeted within time[4] (the time calculation is
// quite different from the other phases).
const int tvaPhaseRelease = 6;

// It's PHASE_DEAD, Jim.
const int tvaPhaseDead = 7;

/// Port of upstream `TVA`.
class TVA {
  final PartialContext partial;
  final LA32Ramp ampRamp;
  final SystemParam system;

  late PartContext part;
  late PartialParam partialParam;
  RhythmTemp? rhythmTemp;

  bool playing = false;

  int biasAmpSubtraction = 0;
  int veloAmpSubtraction = 0;
  int keyTimeSubtraction = 0;

  int target = 0; // Bit8u upstream.
  int phase = tvaPhaseDead;

  // CONFIRMED: Matches a table in ROM - haven't got around to coming up
  // with a formula for it yet.
  static const List<int> _biasLevelToAmpSubtractionCoeff = [
    255,
    187,
    137,
    100,
    74,
    54,
    40,
    29,
    21,
    15,
    10,
    5,
    0,
  ];

  static late Uint8List _envLogarithmicTime;
  static late Uint8List _levelToAmpSubtraction;
  static late Uint8List _masterVolToAmpSubtraction;

  static void initTables(Tables tables) {
    _envLogarithmicTime = tables.envLogarithmicTime;
    _levelToAmpSubtraction = tables.levelToAmpSubtraction;
    _masterVolToAmpSubtraction = tables.masterVolToAmpSubtraction;
  }

  TVA(this.partial, this.ampRamp)
    : system = partial.getSynth().system,
      phase = tvaPhaseDead;

  void _startRamp(int newTarget, int newIncrement, int newPhase) {
    // Bit8u arguments upstream: mask to 8 bits (Bit8u truncation).
    target = newTarget & 0xFF;
    phase = newPhase;
    ampRamp.startRamp(target, newIncrement & 0xFF);
  }

  void _end(int newPhase) {
    phase = newPhase;
    playing = false;
  }

  static int _multBias(int biasLevel, int bias) {
    // biasLevel is a Bit8u index (0-12 upstream).
    return (bias * _biasLevelToAmpSubtractionCoeff[biasLevel]) >> 5;
  }

  static int _calcBiasAmpSubtraction(int biasPoint, int biasLevel, int key) {
    if ((biasPoint & 0x40) == 0) {
      var bias = biasPoint + 33 - key;
      if (bias > 0) {
        return _multBias(biasLevel, bias);
      }
    } else {
      var bias = biasPoint - 31 - key;
      if (bias < 0) {
        bias = -bias;
        return _multBias(biasLevel, bias);
      }
    }
    return 0;
  }

  static int _calcBiasAmpSubtractions(PartialParam partialParam, int key) {
    var biasAmpSubtraction1 = _calcBiasAmpSubtraction(
      partialParam.tva.biasPoint1,
      partialParam.tva.biasLevel1,
      key,
    );
    if (biasAmpSubtraction1 > 255) {
      return 255;
    }
    var biasAmpSubtraction2 = _calcBiasAmpSubtraction(
      partialParam.tva.biasPoint2,
      partialParam.tva.biasLevel2,
      key,
    );
    if (biasAmpSubtraction2 > 255) {
      return 255;
    }
    var biasAmpSubtraction = biasAmpSubtraction1 + biasAmpSubtraction2;
    if (biasAmpSubtraction > 255) {
      return 255;
    }
    return biasAmpSubtraction;
  }

  static int _calcVeloAmpSubtraction(int veloSensitivity, int velocity) {
    // FIXME:KG: Better variable names
    var velocityMult = veloSensitivity - 50;
    var absVelocityMult = velocityMult < 0 ? -velocityMult : velocityMult;
    // Upstream: signed(unsigned(velocityMult * (signed(velocity) - 64)) << 2).
    // Dart int is 64-bit, so apply the Bit32u mask before the << 2 and
    // reinterpret as Bit32s with toSigned(32).
    velocityMult =
        ((velocityMult * (velocity.toSigned(32) - 64) & 0xFFFFFFFF) << 2)
            .toSigned(32);
    return absVelocityMult - (velocityMult >> 8); // arithmetic shift.
  }

  static int _calcBasicAmp(
    PartialContext partial,
    SystemParam system,
    PartialParam partialParam,
    int partVolume,
    RhythmTemp? rhythmTemp,
    int biasAmpSubtraction,
    int veloAmpSubtraction,
    int expression,
    bool hasRingModQuirk,
  ) {
    var amp = 155;

    if (!(hasRingModQuirk
        ? partial.isRingModulatingNoMix()
        : partial.isRingModulatingSlave())) {
      // Table indices are Bit8u upstream.
      amp -= _masterVolToAmpSubtraction[system.masterVol & 0xFF];
      if (amp < 0) {
        return 0;
      }
      amp -= _levelToAmpSubtraction[partVolume & 0xFF];
      if (amp < 0) {
        return 0;
      }
      amp -= _levelToAmpSubtraction[expression & 0xFF];
      if (amp < 0) {
        return 0;
      }
      if (rhythmTemp != null) {
        amp -= _levelToAmpSubtraction[rhythmTemp.outputLevel & 0xFF];
        if (amp < 0) {
          return 0;
        }
      }
    }
    amp -= biasAmpSubtraction;
    if (amp < 0) {
      return 0;
    }
    amp -= _levelToAmpSubtraction[partialParam.tva.level & 0xFF];
    if (amp < 0) {
      return 0;
    }
    amp -= veloAmpSubtraction;
    if (amp < 0) {
      return 0;
    }
    if (amp > 155) {
      amp = 155;
    }
    amp -= partialParam.tvf.resonance >> 1;
    if (amp < 0) {
      return 0;
    }
    return amp;
  }

  static int _calcKeyTimeSubtraction(int envTimeKeyfollow, int key) {
    if (envTimeKeyfollow == 0) {
      return 0;
    }
    // Dart >> on a negative value is an arithmetic shift, matching the
    // upstream portability note.
    return (key - 60) >> (5 - envTimeKeyfollow);
  }

  void reset(
    PartContext newPart,
    PartialParam newPartialParam,
    RhythmTemp? newRhythmTemp,
  ) {
    part = newPart;
    partialParam = newPartialParam;
    rhythmTemp = newRhythmTemp;

    playing = true;

    var key = partial.getPoly().getKey();
    var velocity = partial.getPoly().getVelocity();

    keyTimeSubtraction = _calcKeyTimeSubtraction(
      partialParam.tva.envTimeKeyfollow,
      key,
    );

    biasAmpSubtraction = _calcBiasAmpSubtractions(partialParam, key);
    veloAmpSubtraction = _calcVeloAmpSubtraction(
      partialParam.tva.veloSensitivity,
      velocity,
    );

    var newTarget = _calcBasicAmp(
      partial,
      system,
      partialParam,
      part.getVolume(),
      newRhythmTemp,
      biasAmpSubtraction,
      veloAmpSubtraction,
      part.getExpression(),
      partial.getSynth().controlROMFeatures.quirkRingModulationNoMix,
    );
    int newPhase;
    if (partialParam.tva.envTime(0) == 0) {
      // Initially go to the TVA_PHASE_ATTACK target amp, and spend the
      // next phase going from there to the TVA_PHASE_2 target amp.
      // Note that this means that velocity never affects time for this
      // partial.
      newTarget += partialParam.tva.envLevel(0);
      newPhase = tvaPhaseAttack;
    } else {
      // Initially go to the base amp determined by TVA level, part
      // volume, etc., and spend the next phase going from there to the
      // full TVA_PHASE_ATTACK target amp.
      newPhase = tvaPhaseBasic;
    }

    ampRamp.reset(); // currentAmp = 0

    // "Go downward as quickly as possible".
    // Since the current value is 0, the LA32Ramp will notice that we're
    // already at or below the target and trying to go downward, and
    // therefore jump to the target immediately and raise an interrupt.
    // Bit8u(newTarget) upstream: mask to 8 bits (Bit8u truncation).
    _startRamp(newTarget & 0xFF, 0x80 | 127, newPhase);
  }

  void startAbort() {
    _startRamp(64, 0x80 | 127, tvaPhaseRelease);
  }

  void startDecay() {
    if (phase >= tvaPhaseRelease) {
      return;
    }
    int newIncrement;
    if (partialParam.tva.envTime(4) == 0) {
      newIncrement = 1;
    } else {
      // Bit8u newIncrement upstream: -envTime[4] truncated to 8 bits
      // (Bit8u truncation), e.g. -10 becomes 246 (0xF6).
      newIncrement = (-partialParam.tva.envTime(4)) & 0xFF;
    }
    // The next time nextPhase() is called, it will think
    // TVA_PHASE_RELEASE has finished and the partial will be aborted.
    _startRamp(0, newIncrement, tvaPhaseRelease);
  }

  void handleInterrupt() {
    _nextPhase();
  }

  void recalcSustain() {
    // We get pinged periodically by the pitch code to recalculate our
    // values when in sustain. This is done so that the TVA will respond
    // to things like MIDI expression and volume changes while it's
    // sustaining, which it otherwise wouldn't do.

    // The check for envLevel[3] == 0 strikes me as slightly dumb. FIXME:
    // Explain why
    if (phase != tvaPhaseSustain || partialParam.tva.envLevel(3) == 0) {
      return;
    }
    // We're sustaining. Recalculate all the values.
    var newTarget = _calcBasicAmp(
      partial,
      system,
      partialParam,
      part.getVolume(),
      rhythmTemp,
      biasAmpSubtraction,
      veloAmpSubtraction,
      part.getExpression(),
      partial.getSynth().controlROMFeatures.quirkRingModulationNoMix,
    );
    newTarget += partialParam.tva.envLevel(3);

    // Although we're in TVA_PHASE_SUSTAIN at this point, we cannot be
    // sure that there is no active ramp at the moment. In case the
    // channel volume or the expression changes frequently, the
    // previously started ramp may still be in progress. Real hardware
    // units ignore this possibility and rely on the assumption that the
    // target is the current amp. This is OK in most situations but when
    // the ramp that is currently in progress needs to change direction
    // due to a volume/expression update, this leads to a jump in the
    // amp that is audible as an unpleasant click. To avoid that, we
    // compare the newTarget with the actual current ramp value and
    // correct the direction if necessary.
    var targetDelta = newTarget - target;

    // Calculate an increment to get to the new amp value in a short,
    // more or less consistent amount of time.
    // Bit8u newIncrement upstream: assignments truncate to 8 bits.
    int newIncrement;
    bool descending = targetDelta < 0;
    if (!descending) {
      // Bit8u(targetDelta) upstream.
      newIncrement = (_envLogarithmicTime[targetDelta & 0xFF] - 2) & 0xFF;
    } else {
      // Bit8u(-targetDelta) upstream.
      newIncrement =
          ((_envLogarithmicTime[(-targetDelta) & 0xFF] - 2) | 0x80) & 0xFF;
    }
    if (part.getSynth().isNiceAmpRampEnabled() &&
        (descending != ampRamp.isBelowCurrent(newTarget))) {
      newIncrement ^= 0x80;
    }

    // Configure so that once the transition's complete and nextPhase()
    // is called, we'll just re-enter sustain phase (or decay phase,
    // depending on parameters at the time).
    _startRamp(newTarget & 0xFF, newIncrement & 0xFF, tvaPhaseSustain - 1);
  }

  bool isPlaying() {
    return playing;
  }

  int getPhase() {
    return phase;
  }

  void _nextPhase() {
    if (phase >= tvaPhaseDead || !playing) {
      return;
    }
    var newPhase = phase + 1;

    if (newPhase == tvaPhaseDead) {
      _end(newPhase);
      return;
    }

    var allLevelsZeroFromNowOn = false;
    if (partialParam.tva.envLevel(3) == 0) {
      if (newPhase == tvaPhase4) {
        allLevelsZeroFromNowOn = true;
      } else if (!partial.getSynth().controlROMFeatures.quirkTVAZeroEnvLevels &&
          partialParam.tva.envLevel(2) == 0) {
        if (newPhase == tvaPhase3) {
          allLevelsZeroFromNowOn = true;
        } else if (partialParam.tva.envLevel(1) == 0) {
          if (newPhase == tvaPhase2) {
            allLevelsZeroFromNowOn = true;
          } else if (partialParam.tva.envLevel(0) == 0) {
            if (newPhase == tvaPhaseAttack) {
              // This line added, missing in ROM - FIXME: Add description
              // of repercussions.
              allLevelsZeroFromNowOn = true;
            }
          }
        }
      }
    }

    int newTarget;
    var newIncrement = 0; // Initialised to please compilers.
    var envPointIndex = phase;

    if (!allLevelsZeroFromNowOn) {
      newTarget = _calcBasicAmp(
        partial,
        system,
        partialParam,
        part.getVolume(),
        rhythmTemp,
        biasAmpSubtraction,
        veloAmpSubtraction,
        part.getExpression(),
        partial.getSynth().controlROMFeatures.quirkRingModulationNoMix,
      );

      if (newPhase == tvaPhaseSustain || newPhase == tvaPhaseRelease) {
        if (partialParam.tva.envLevel(3) == 0) {
          _end(newPhase);
          return;
        }
        if (!partial.getPoly().canSustain()) {
          newPhase = tvaPhaseRelease;
          newTarget = 0;
          // Bit8u(-envTime[4]) when masked in _startRamp below; kept as
          // a signed int here exactly as upstream's int newIncrement.
          newIncrement = -partialParam.tva.envTime(4);
          if (newIncrement == 0) {
            // We can't let the increment be 0, or there would be no
            // emulated interrupt. So we do an "upward" increment, which
            // should set the amp to 0 extremely quickly and cause an
            // "interrupt" to bring us back to nextPhase().
            newIncrement = 1;
          }
        } else {
          newTarget += partialParam.tva.envLevel(3);
          newIncrement = 0;
        }
      } else {
        newTarget += partialParam.tva.envLevel(envPointIndex);
      }
    } else {
      newTarget = 0;
    }

    if ((newPhase != tvaPhaseSustain && newPhase != tvaPhaseRelease) ||
        allLevelsZeroFromNowOn) {
      var envTimeSetting = partialParam.tva.envTime(envPointIndex);

      if (newPhase == tvaPhaseAttack) {
        // Dart >> is an arithmetic shift; velocity is widened from
        // Bit8u via toSigned(32) semantics (values 0-127 fit either way).
        envTimeSetting -=
            (partial.getPoly().getVelocity().toSigned(32) - 64) >>
            (6 - partialParam.tva.envTimeVeloSensitivity);

        if (envTimeSetting <= 0 &&
            partialParam.tva.envTime(envPointIndex) != 0) {
          envTimeSetting = 1;
        }
      } else {
        envTimeSetting -= keyTimeSubtraction;
      }
      if (envTimeSetting > 0) {
        var targetDelta = newTarget - target;
        if (targetDelta <= 0) {
          if (targetDelta == 0) {
            // target and newTarget are the same. We can't have an
            // increment of 0 or we wouldn't get an emulated interrupt.
            // So instead make the target one less than it really should
            // be and set targetDelta accordingly.
            targetDelta = -1;
            newTarget--;
            if (newTarget < 0) {
              // Oops, newTarget is less than zero now, so let's do it the
              // other way: make newTarget one more than it really
              // should've been and set targetDelta accordingly.
              // FIXME (apparent bug in real firmware): this means
              // targetDelta will be positive just below here where it's
              // inverted, and we'll end up using envLogarithmicTime[-1]
              // (as a Bit8u index, 255), and we'll be setting
              // newIncrement to be descending later on, etc..
              targetDelta = 1;
              newTarget = -newTarget;
            }
          }
          targetDelta = -targetDelta;
          // Bit8u(targetDelta) upstream.
          newIncrement =
              _envLogarithmicTime[targetDelta & 0xFF] - envTimeSetting;
          if (newIncrement <= 0) {
            newIncrement = 1;
          }
          newIncrement = newIncrement | 0x80;
        } else {
          // FIXME: The last 22 or so entries in this table are 128 -
          // surely that fucks things up, since that ends up being -128
          // signed?
          // Bit8u(targetDelta) upstream.
          newIncrement =
              _envLogarithmicTime[targetDelta & 0xFF] - envTimeSetting;
          if (newIncrement <= 0) {
            newIncrement = 1;
          }
        }
      } else {
        newIncrement = newTarget >= target ? (0x80 | 127) : 127;
      }

      // FIXME: What's the point of this? It's checked or set to
      // non-zero everywhere above.
      if (newIncrement == 0) {
        newIncrement = 1;
      }
    }

    // Bit8u(newTarget) / Bit8u(newIncrement) upstream: Bit8u truncation.
    _startRamp(newTarget & 0xFF, newIncrement & 0xFF, newPhase);
  }
}
