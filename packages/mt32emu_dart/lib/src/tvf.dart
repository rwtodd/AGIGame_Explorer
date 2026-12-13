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
// Pure-Dart port of TVF.h / TVF.cpp from munt libmt32emu 2.8.4.

import 'dart:typed_data';

import 'la32_ramp.dart';
import 'partial_context.dart';
import 'structures.dart';
import 'tables.dart';

/// Port of upstream `TVF` (time-varying filter envelope).
///
/// Note that when entering nextPhase(), newPhase is set to phase + 1,
/// and the descriptions/names below refer to newPhase's value.
class TVF {
  // When this is the target phase, level[0] is targeted within time[0].
  // Note that this phase is always set up in reset(), not nextPhase().
  // ignore: unused_field
  static const int _phaseAttack = 1;
  // When this is the target phase, level[1] is targeted within time[1].
  static const int _phase2 = 2;
  // When this is the target phase, level[2] is targeted within time[2].
  // ignore: unused_field
  static const int _phase3 = 3;
  // When this is the target phase, level[3] is targeted within time[3].
  // ignore: unused_field
  static const int _phase4 = 4;
  // When this is the target phase, immediately goes to PHASE_RELEASE
  // unless the poly is set to sustain. Otherwise level[3] is continued
  // with increment 0 - no phase change will occur until some external
  // influence (like pedal release).
  static const int _phaseSustain = 5;
  // 0 is targeted within time[4] (the time calculation is quite
  // different from the other phases).
  static const int _phaseRelease = 6;
  // 0 is targeted with increment 0 (thus theoretically staying that
  // way forever).
  static const int _phaseDone = 7;

  /// Upstream static `envLogarithmicTime` pointer, bound by [initTables].
  static late Uint8List _envLogarithmicTime;

  static void initTables(Tables tables) {
    _envLogarithmicTime = tables.envLogarithmicTime;
  }

  final PartialContext partial;
  final LA32Ramp cutoffModifierRamp;
  PartialParam? _partialParam;

  int _baseCutoff = 0; // Bit8u upstream.
  int _keyTimeSubtraction = 0;
  int _levelMult = 0; // unsigned int upstream.

  int _target = 0; // Bit8u upstream.
  int _phase = 0; // unsigned int upstream.

  TVF(this.partial, this.cutoffModifierRamp);

  // Upstream: Bit8u parameters, so both arguments truncate to 8 bits.
  // Dart int is 64-bit, hence the & 0xFF masks (e.g. startDecay passes
  // a negative increment upstream, which wraps to a Bit8u).
  void _startRamp(int newTarget, int newIncrement, int newPhase) {
    _target = newTarget & 0xFF;
    _phase = newPhase;
    cutoffModifierRamp.startRamp(newTarget & 0xFF, newIncrement & 0xFF);
  }

  static int _calcBaseCutoff(
    PartialParam partialParam,
    int basePitch,
    int key,
    bool quirkTVFBaseCutoffLimit,
  ) {
    // This table matches the values used by a real LAPC-I.
    const biasLevelToBiasMult = [
      85,
      42,
      21,
      16,
      10,
      5,
      2,
      0,
      -2,
      -5,
      -10,
      -16,
      -21,
      -74,
      -85,
    ];
    // These values represent unique options with no consistent pattern,
    // so we have to use something like a table in any case.
    // The table entries, when divided by 21, match approximately what
    // the manual claims:
    // -1, -1/2, -1/4, 0, 1/8, 1/4, 3/8, 1/2, 5/8, 3/4, 7/8, 1, 5/4, 3/2, 2, s1, s2
    // Note that the entry for 1/8 is rounded to 2 (from 1/8 * 21 =
    // 2.625), which seems strangely inaccurate compared to the others.
    const keyfollowMult21 = [
      -21,
      -10,
      -5,
      0,
      2,
      5,
      8,
      10,
      13,
      16,
      18,
      21,
      26,
      32,
      42,
      21,
      21,
    ];
    var baseCutoff =
        keyfollowMult21[partialParam.tvf.keyfollow] -
        keyfollowMult21[partialParam.wg.pitchKeyfollow];
    // baseCutoff range now: -63 to 63
    baseCutoff *= key - 60;
    // baseCutoff range now: -3024 to 3024
    final biasPoint = partialParam.tvf.biasPoint;
    if ((biasPoint & 0x40) == 0) {
      // biasPoint range here: 0 to 63
      var bias = biasPoint + 33 - key; // bias range here: -75 to 84
      if (bias > 0) {
        bias = -bias; // bias range here: -1 to -84
        baseCutoff += bias * biasLevelToBiasMult[partialParam.tvf.biasLevel];
        // Calculation range: -7140 to 7140
        // baseCutoff range now: -10164 to 10164
      }
    } else {
      // biasPoint range here: 64 to 127
      final bias = biasPoint - 31 - key; // bias range here: -75 to 84
      if (bias < 0) {
        baseCutoff += bias * biasLevelToBiasMult[partialParam.tvf.biasLevel];
        // Calculation range: -6375 to 6375
        // baseCutoff range now: -9399 to 9399
      }
    }
    // baseCutoff range now: -10164 to 10164
    baseCutoff += ((partialParam.tvf.cutoff << 4) - 800);
    // baseCutoff range now: -10964 to 10964
    if (baseCutoff >= 0) {
      // FIXME: Potentially bad if baseCutoff ends up below -2056?
      // basePitch is Bit32u upstream, so mask to 32 bits before the
      // unsigned shift; Dart int is 64-bit.
      final pitchDeltaThing =
          ((basePitch & 0xFFFFFFFF) >> 4) + baseCutoff - 3584;
      if (pitchDeltaThing > 0) {
        baseCutoff -= pitchDeltaThing;
      }
    } else if (quirkTVFBaseCutoffLimit) {
      if (baseCutoff <= -0x400) {
        baseCutoff = -400;
      }
    } else {
      if (baseCutoff < -2048) {
        baseCutoff = -2048;
      }
    }
    baseCutoff += 2056;
    // Arithmetic right shift on a possibly negative int, as upstream.
    // Dart >> is arithmetic for signed values, matching.
    baseCutoff >>= 4;
    if (baseCutoff > 255) {
      baseCutoff = 255;
    }
    // Bit8u cast upstream: truncate to 8 bits.
    return baseCutoff & 0xFF;
  }

  void reset(PartialParam partialParam, int basePitch) {
    _partialParam = partialParam;

    final key = partial.getPoly().getKey();
    final velocity = partial.getPoly().getVelocity();

    _baseCutoff = _calcBaseCutoff(
      partialParam,
      basePitch,
      key,
      partial.getSynth().controlROMFeatures.quirkTVFBaseCutoffLimit,
    );

    var newLevelMult = velocity * partialParam.tvf.envVeloSensitivity;
    // Arithmetic shift (signed int upstream); values here are >= 0.
    newLevelMult >>= 6;
    newLevelMult += 109 - partialParam.tvf.envVeloSensitivity;
    // Dart >> is arithmetic, matching upstream's signed(key) shift.
    newLevelMult += (key - 60) >> (4 - partialParam.tvf.envDepthKeyfollow);
    if (newLevelMult < 0) {
      newLevelMult = 0;
    }
    newLevelMult *= partialParam.tvf.envDepth;
    newLevelMult >>= 6;
    if (newLevelMult > 255) {
      newLevelMult = 255;
    }
    _levelMult = newLevelMult;

    if (partialParam.tvf.envTimeKeyfollow != 0) {
      // Arithmetic shift, matching upstream's signed(key) shift.
      _keyTimeSubtraction =
          (key - 60) >> (5 - partialParam.tvf.envTimeKeyfollow);
    } else {
      _keyTimeSubtraction = 0;
    }

    final newTarget = (newLevelMult * partialParam.tvf.envLevel(0)) >> 8;
    final envTimeSetting = partialParam.tvf.envTime(0) - _keyTimeSubtraction;
    int newIncrement;
    if (envTimeSetting <= 0) {
      newIncrement = (0x80 | 127);
    } else {
      newIncrement = _envLogarithmicTime[newTarget] - envTimeSetting;
      if (newIncrement <= 0) {
        newIncrement = 1;
      }
    }
    cutoffModifierRamp.reset();
    _startRamp(newTarget, newIncrement, _phase2 - 1);
  }

  /// Returns the base cutoff (without envelope modification).
  /// The base cutoff is calculated when reset() is called and remains
  /// static for the lifetime of the partial.
  /// Barring bugs, the number returned is confirmed accurate
  /// (based on specs from Mok).
  int getBaseCutoff() => _baseCutoff;

  void handleInterrupt() {
    _nextPhase();
  }

  void startDecay() {
    if (_phase >= _phaseRelease) {
      return;
    }
    final partialParam = _partialParam!;
    if (partialParam.tvf.envTime(4) == 0) {
      _startRamp(0, 1, _phaseDone - 1);
    } else {
      // Upstream passes the negated Bit8u to a Bit8u parameter, so it
      // wraps mod 256; _startRamp masks & 0xFF.
      _startRamp(0, -partialParam.tvf.envTime(4), _phaseDone - 1);
    }
  }

  void _nextPhase() {
    final newPhase = _phase + 1;
    final partialParam = _partialParam!;

    switch (newPhase) {
      case _phaseDone:
        _startRamp(0, 0, newPhase);
        return;
      case _phaseSustain:
      case _phaseRelease:
        // FIXME: Afaict newPhase should never be PHASE_RELEASE here.
        // And if it were, this is an odd way to handle it.
        if (!partial.getPoly().canSustain()) {
          _phase = newPhase; // FIXME: Correct?
          startDecay(); // FIXME: This should actually start decay even
          // if phase is already 6. Does that matter?
          return;
        }
        _startRamp(
          (_levelMult * partialParam.tvf.envLevel(3)) >> 8,
          0,
          newPhase,
        );
        return;
      default:
        break;
    }

    final envPointIndex = _phase;
    final envTimeSetting =
        partialParam.tvf.envTime(envPointIndex) - _keyTimeSubtraction;

    var newTarget =
        (_levelMult * partialParam.tvf.envLevel(envPointIndex)) >> 8;
    int newIncrement;
    if (envTimeSetting > 0) {
      var targetDelta = newTarget - _target;
      if (targetDelta == 0) {
        if (newTarget == 0) {
          targetDelta = 1;
          newTarget = 1;
        } else {
          targetDelta = -1;
          newTarget--;
        }
      }
      newIncrement =
          _envLogarithmicTime[targetDelta < 0 ? -targetDelta : targetDelta] -
          envTimeSetting;
      if (newIncrement <= 0) {
        newIncrement = 1;
      }
      if (targetDelta < 0) {
        newIncrement |= 0x80;
      }
    } else {
      newIncrement = newTarget >= _target ? (0x80 | 127) : 127;
    }
    _startRamp(newTarget, newIncrement, newPhase);
  }
}
