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
// Pure-Dart port of LA32Ramp.h / LA32Ramp.cpp from munt libmt32emu 2.8.4.

import 'dart:typed_data';

import 'tables.dart';

/// Emulates the LA-32's implementation of "ramps": a smooth transition
/// from one value to another, handled entirely within the LA-32, for
/// amplitude and filter cutoff values.
///
/// The 8095 starts ramps by setting a target value (0-255) and a speed
/// ("increment"). The most significant bit of increment sets the
/// direction (set: downward, clear: upward); the lower 7 bits set the
/// speed. If increment is 0, no change is made and no interrupt is
/// raised. Otherwise current is gradually moved toward the target and
/// an interrupt is raised once it is reached (after a simulated delay;
/// see [_interruptTime]).
class LA32Ramp {
  // SEMI-CONFIRMED from sample analysis. (Upstream TARGET_SHIFTS.)
  static const int _targetShifts = 18;
  static const int _maxCurrent = 0xFF << _targetShifts;

  // We simulate the delay in handling "target was reached" interrupts by
  // waiting this many samples before setting interruptRaised.
  // FIXME: This should vary with the sample rate, but doesn't.
  // SEMI-CONFIRMED: hard to pin down; matches observed captures.
  static const int _interruptTime = 7;

  /// Upstream static `exp9` pointer, bound by [initTables].
  static late Uint16List _exp9;

  static void initTables(Tables tables) {
    _exp9 = tables.exp9;
  }

  int _current = 0; // Bit32u upstream.
  int _largeTarget = 0;
  int _largeIncrement = 0;
  // Upstream leaves this uninitialized in the constructor; it is only
  // read after startRamp()/reset() sets it. Dart initializes false.
  bool _descending = false;

  int _interruptCountdown = 0;
  bool _interruptRaised = false;

  LA32Ramp();

  void startRamp(int target, int increment) {
    // Bit8u arguments: mask to 8 bits (upstream parameter type).
    target &= 0xFF;
    increment &= 0xFF;
    // CONFIRMED: From sample analysis, this appears to be very accurate.
    if (increment == 0) {
      _largeIncrement = 0;
    } else {
      // Three bits in the fractional part, no need to interpolate
      // (unsigned int)(EXP2F(((increment & 0x7F) + 24) / 8.0f) + 0.125f)
      final expArg = increment & 0x7F;
      // ~(expArg << 6) & 511: upstream Bit32u bitwise-not, then masked
      // to 9 bits for the table index. Dart int is 64-bit, so apply the
      // 32-bit mask before the 9-bit mask to match Bit32u wrap.
      final expIndex = (~(expArg << 6) & 0xFFFFFFFF) & 511;
      _largeIncrement = 8191 - _exp9[expIndex];
      _largeIncrement <<= expArg >> 3;
      _largeIncrement += 64;
      _largeIncrement >>= 9;
    }
    _descending = (increment & 0x80) != 0;
    if (_descending) {
      // CONFIRMED: descending increments are slightly faster.
      _largeIncrement++;
    }

    _largeTarget = (target << _targetShifts) & 0xFFFFFFFF; // Bit32u wrap.
    _interruptCountdown = 0;
    _interruptRaised = false;
  }

  /// Bit32u return value.
  int nextValue() {
    if (_interruptCountdown > 0) {
      _interruptCountdown--;
      if (_interruptCountdown == 0) {
        _interruptRaised = true;
      }
    } else if (_largeIncrement != 0) {
      // CONFIRMED: when increment is 0 the current value does not change
      // and no interrupt fires (handled by the branch above).
      if (_descending) {
        // Lowering current value.
        if (_largeIncrement > _current) {
          _current = _largeTarget;
          _interruptCountdown = _interruptTime;
        } else {
          // Bit32u subtraction; guarded above, mask for faithfulness.
          _current = (_current - _largeIncrement) & 0xFFFFFFFF;
          if (_current <= _largeTarget) {
            _current = _largeTarget;
            _interruptCountdown = _interruptTime;
          }
        }
      } else {
        // Raising current value.
        if (_maxCurrent - _current < _largeIncrement) {
          _current = _largeTarget;
          _interruptCountdown = _interruptTime;
        } else {
          // Bit32u addition; guarded above, mask for faithfulness.
          _current = (_current + _largeIncrement) & 0xFFFFFFFF;
          if (_current >= _largeTarget) {
            _current = _largeTarget;
            _interruptCountdown = _interruptTime;
          }
        }
      }
    }
    return _current;
  }

  bool checkInterrupt() {
    final wasRaised = _interruptRaised;
    _interruptRaised = false;
    return wasRaised;
  }

  void reset() {
    _current = 0;
    _largeTarget = 0;
    _largeIncrement = 0;
    _descending = false;
    _interruptCountdown = 0;
    _interruptRaised = false;
  }

  // Beyond the LA32 ramp interface; see upstream TVA::recalcSustain().
  bool isBelowCurrent(int target) {
    // Bit32u(target << TARGET_SHIFTS) < current. Target is Bit8u.
    return ((target & 0xFF) << _targetShifts) & 0xFFFFFFFF < _current;
  }
}
