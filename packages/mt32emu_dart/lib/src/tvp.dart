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
// Pure-Dart port of TVP.h / TVP.cpp from munt libmt32emu 2.8.4.

import 'partial_context.dart';
import 'structures.dart';

// FIXME: Add Explanation
const List<int> _lowerDurationToDivisor = <int>[
  34078,
  37162,
  40526,
  44194,
  48194,
  52556,
  57312,
  62499,
];

// These values represent unique options with no consistent pattern, so we have to use something like a table in any case.
// The table matches exactly what the manual claims (when divided by 8192):
// -1, -1/2, -1/4, 0, 1/8, 1/4, 3/8, 1/2, 5/8, 3/4, 7/8, 1, 5/4, 3/2, 2, s1, s2
// ...except for the last two entries, which are supposed to be "1 cent above 1" and "2 cents above 1", respectively. They can only be roughly approximated with this integer math.
const List<int> _pitchKeyfollowMult = <int>[
  -8192,
  -4096,
  -2048,
  0,
  1024,
  2048,
  3072,
  4096,
  5120,
  6144,
  7168,
  8192,
  10240,
  12288,
  16384,
  8198,
  8226,
];

// Note: Keys < 60 use keyToPitchTable[60 - key], keys >= 60 use keyToPitchTable[key - 60].
// FIXME: This table could really be shorter, since we never use e.g. key 127.
const List<int> _keyToPitchTable = <int>[
  0,
  341,
  683,
  1024,
  1365,
  1707,
  2048,
  2389,
  2731,
  3072,
  3413,
  3755,
  4096,
  4437,
  4779,
  5120,
  5461,
  5803,
  6144,
  6485,
  6827,
  7168,
  7509,
  7851,
  8192,
  8533,
  8875,
  9216,
  9557,
  9899,
  10240,
  10581,
  10923,
  11264,
  11605,
  11947,
  12288,
  12629,
  12971,
  13312,
  13653,
  13995,
  14336,
  14677,
  15019,
  15360,
  15701,
  16043,
  16384,
  16725,
  17067,
  17408,
  17749,
  18091,
  18432,
  18773,
  19115,
  19456,
  19797,
  20139,
  20480,
  20821,
  21163,
  21504,
  21845,
  22187,
  22528,
  22869,
];

// We want to do processing 4000 times per second. FIXME: This is pretty arbitrary.
const int _nominalProcessTimerPeriodSamples =
    32000 ~/ 4000; // SAMPLE_RATE / 4000

// In all hardware units we emulate, the main clock frequency of the MCU is 12MHz.
// However, the MCU used in the 3rd-gen sound modules (like CM-500 and LAPC-N)
// is significantly faster. Importantly, the software timer also works faster,
// yet this fact has been seemingly missed. To be more specific, the software timer
// ticks each 8 "state times", and 1 state time equals to 3 clock periods
// for 8095 and 8098 but 2 clock periods for 80C198. That is, on MT-32 and CM-32L,
// the software timer tick rate is 12,000,000 / 3 / 8 = 500kHz, but on the 3rd-gen
// devices it's 12,000,000 / 2 / 8 = 750kHz instead.

// For 1st- and 2nd-gen devices, the timer ticks at 500kHz. This is how much to increment
// timeElapsed once 16 samples passes. We multiply by 16 to get rid of the fraction
// and deal with just integers.
const int _processTimerTicksPerSampleX16_1N2Gen =
    (500000 << 4) ~/ 32000; // SAMPLE_RATE
// For 3rd-gen devices, the timer ticks at 750kHz. This is how much to increment
// timeElapsed once 16 samples passes. We multiply by 16 to get rid of the fraction
// and deal with just integers.
const int _processTimerTicksPerSampleX16_3Gen =
    (750000 << 4) ~/ 32000; // SAMPLE_RATE

int _keyToPitch(int key) {
  // We're using a table to do: return round_to_nearest_or_even((key - 60) * (4096.0 / 12.0))
  // Banker's rounding is just slightly annoying to do in C++
  final k = key;
  final pitch = _keyToPitchTable[(k - 60).abs()];
  // Bit16s assignment: truncate to signed 16 bits.
  return (key < 60 ? -pitch : pitch).toSigned(16);
}

int _coarseToPitch(int coarse) {
  // Bit8u argument: coarse is already a byte from the packed params.
  return (coarse - 36) * 4096 ~/ 12; // One semitone per coarse offset
}

int _fineToPitch(int fine) {
  return (fine - 50) * 4096 ~/ 1200; // One cent per fine offset
}

int _calcBasePitch(
  PartialContext partial,
  PartialParam partialParam,
  PatchTemp patchTemp,
  int key,
  ControlROMFeatureSet controlROMFeatures,
) {
  var basePitch = _keyToPitch(key); // Bit32s upstream.
  // Arithmetic shift: Dart >> on a (possibly negative) int is arithmetic,
  // matching the upstream PORTABILITY NOTE.
  basePitch =
      (basePitch * _pitchKeyfollowMult[partialParam.wg.pitchKeyfollow]) >> 13;
  basePitch += _coarseToPitch(partialParam.wg.pitchCoarse);
  basePitch += _fineToPitch(partialParam.wg.pitchFine);
  if (controlROMFeatures.quirkKeyShift) {
    // NOTE:Mok: This is done on MT-32, but not LAPC-I:
    basePitch += _coarseToPitch(patchTemp.patch.keyShift + 12);
  }
  basePitch += _fineToPitch(patchTemp.patch.fineTune);

  final controlROMPCMStruct = partial.getControlROMPCMStruct();
  if (controlROMPCMStruct != null) {
    // (Bit32s(pitchMSB) << 8) | Bit32s(pitchLSB): the cast is a no-op for
    // byte values; mask to 32 bits for Bit32s faithfulness.
    basePitch +=
        (((controlROMPCMStruct.pitchMSB & 0xFF) << 8) |
                (controlROMPCMStruct.pitchLSB & 0xFF))
            .toSigned(32);
  } else {
    if ((partialParam.wg.waveform & 1) == 0) {
      basePitch += 37133; // This puts Middle C at around 261.64Hz (assuming no other modifications, masterTune of 64, etc.)
    } else {
      // Sawtooth waves are effectively double the frequency of square waves.
      // Thus we add 4096 less than for square waves here, which results in halving the frequency.
      basePitch += 33037;
    }
  }

  // MT-32 GEN0 does 16-bit calculations here, allowing an integer overflow.
  // This quirk is observable playing the patch defined for timbre "HIT BOTTOM" in Larry 3.
  // Note, the upper bound isn't checked either.
  if (controlROMFeatures.quirkBasePitchOverflow) {
    basePitch = basePitch & 0xffff;
  } else if (basePitch < 0) {
    basePitch = 0;
  } else if (basePitch > 59392) {
    basePitch = 59392;
  }
  // Bit32u return value.
  return basePitch.toSigned(32) & 0xFFFFFFFF;
}

int _calcVeloMult(int veloSensitivity, int velocity) {
  if (veloSensitivity == 0) {
    return 21845; // aka floor(4096 / 12 * 64), aka ~64 semitones
  }
  final reversedVelocity = 127 - velocity;
  final int scaledReversedVelocity;
  if (veloSensitivity > 3) {
    // Note that on CM-32L/LAPC-I veloSensitivity is never > 3, since it's clipped to 3 by the max tables.
    // MT-32 GEN0 has a bug here that leads to unspecified behaviour. We assume it is as follows.
    // Dart &: (3 - veloSensitivity) may be negative; & 0x1f keeps the low
    // five bits, giving the same shift count as upstream's int arithmetic.
    scaledReversedVelocity =
        (reversedVelocity << 8) >> ((3 - veloSensitivity) & 0x1f);
  } else {
    scaledReversedVelocity = reversedVelocity << (5 + veloSensitivity);
  }
  // When velocity is 127, the multiplier is 21845, aka ~64 semitones (regardless of veloSensitivity).
  // The lower the velocity, the lower the multiplier. The veloSensitivity determines the amount decreased per velocity value.
  // The minimum multiplier on CM-32L/LAPC-I (with velocity 0, veloSensitivity 3) is 170 (~half a semitone).
  // Bit32u return value: mask to 32 bits.
  return (((32768 - scaledReversedVelocity) * 21845) >> 15) & 0xFFFFFFFF;
}

int _calcTargetPitchOffsetWithoutLFO(
  PartialParam partialParam,
  int levelIndex,
  int velocity,
) {
  final veloMult = _calcVeloMult(
    partialParam.pitchEnv.veloSensitivity,
    velocity,
  );
  var targetPitchOffsetWithoutLFO =
      partialParam.pitchEnv.level(levelIndex) - 50;
  // Arithmetic shift (Dart >> is arithmetic on negative ints), matching
  // the upstream PORTABILITY NOTE.
  targetPitchOffsetWithoutLFO =
      (targetPitchOffsetWithoutLFO * veloMult) >>
      (16 - partialParam.pitchEnv.depth);
  // Bit32s return value.
  return targetPitchOffsetWithoutLFO.toSigned(32);
}

// Shifts val to the left until bit 31 is 1 and returns the number of shifts.
// Dart has no references: [val] is a one-element holder for the upstream
// Bit32u& out-parameter.
int _normalise(List<int> val) {
  int leftShifts;
  for (leftShifts = 0; leftShifts < 31; leftShifts++) {
    if ((val[0] & 0x80000000) != 0) {
      break;
    }
    // Bit32u shift: keep only the low 32 bits (Dart int is 64-bit).
    val[0] = (val[0] << 1) & 0xFFFFFFFF;
  }
  return leftShifts;
}

class TVP {
  final PartialContext partial;
  // FIXME: Only necessary because masterTune calculation is done in the wrong place atm.
  final SystemParam system;

  late PartContext part;
  late PartialParam partialParam;
  late PatchTemp patchTemp;

  final int processTimerTicksPerSampleX16;
  int processTimerIncrement = 0;
  int counter = 0;
  int timeElapsed = 0; // Bit32u upstream.

  int phase = 0;
  int basePitch = 0; // Bit32u upstream.
  int targetPitchOffsetWithoutLFO = 0; // Bit32s upstream.
  int currentPitchOffset = 0; // Bit32s upstream.

  int lfoPitchOffset = 0; // Bit16s upstream.
  // In range -12 - 36
  int timeKeyfollowSubtraction = 0; // Bit8s upstream.

  int pitchOffsetChangePerBigTick = 0; // Bit16s upstream.
  int targetPitchOffsetReachedBigTick = 0; // Bit16u upstream.
  int shifts = 0;

  int pitch = 0; // Bit16u upstream.

  TVP(PartialContext usePartial)
    : partial = usePartial,
      system = usePartial.getSynth().system,
      processTimerTicksPerSampleX16 =
          usePartial.getSynth().controlROMFeatures.quirkFastPitchChanges
          ? _processTimerTicksPerSampleX16_3Gen
          : _processTimerTicksPerSampleX16_1N2Gen;

  void reset(PartContext usePart, PartialParam usePartialParam) {
    part = usePart;
    partialParam = usePartialParam;
    patchTemp = part.getPatchTemp();

    final key = partial.getPoly().getKey();
    final velocity = partial.getPoly().getVelocity();

    // FIXME: We're using a per-TVP timer instead of a system-wide one for convenience.
    timeElapsed = 0;
    processTimerIncrement = 0;

    basePitch = _calcBasePitch(
      partial,
      partialParam,
      patchTemp,
      key,
      partial.getSynth().controlROMFeatures,
    );
    currentPitchOffset = _calcTargetPitchOffsetWithoutLFO(
      partialParam,
      0,
      velocity,
    );
    targetPitchOffsetWithoutLFO = currentPitchOffset;
    phase = 0;

    if (partialParam.pitchEnv.timeKeyfollow != 0) {
      // Arithmetic shift (Dart >> is arithmetic), per the upstream
      // PORTABILITY NOTE. Bit8s assignment: truncate to signed 8 bits.
      timeKeyfollowSubtraction =
          ((key - 60) >> (5 - partialParam.pitchEnv.timeKeyfollow)).toSigned(8);
    } else {
      timeKeyfollowSubtraction = 0;
    }
    lfoPitchOffset = 0;
    counter = 0;
    // Bit16u assignment: truncate basePitch (Bit32u) to 16 bits.
    pitch = basePitch & 0xFFFF;

    // These don't really need to be initialised, but it aids debugging.
    pitchOffsetChangePerBigTick = 0;
    targetPitchOffsetReachedBigTick = 0;
    shifts = 0;
  }

  // Bit32u upstream.
  int getBasePitch() {
    return basePitch;
  }

  void _updatePitch() {
    // Bit32s arithmetic: mask to signed 32 bits after the additions, as
    // Dart int is 64-bit and upstream Bit32s would wrap.
    var newPitch = (basePitch + currentPitchOffset).toSigned(32);
    if (!partial.isPCM() ||
        (partial.getControlROMPCMStruct()!.len & 0x01) == 0) {
      // FIXME: Use !partial->pcmWaveEntry->unaffectedByMasterTune instead
      // FIXME: There are various bugs not yet emulated
      // 171 is ~half a semitone.
      newPitch = (newPitch + partial.getSynth().getMasterTunePitchDelta())
          .toSigned(32);
    }
    if ((partialParam.wg.pitchBenderEnabled & 1) != 0) {
      newPitch = (newPitch + part.getPitchBend()).toSigned(32);
    }

    // MT-32 GEN0 does 16-bit calculations here, allowing an integer overflow.
    // This quirk is exploited e.g. in Colonel's Bequest timbres "Lightning" and "SwmpBackgr".
    if (partial.getSynth().controlROMFeatures.quirkPitchEnvelopeOverflow) {
      newPitch = newPitch & 0xffff;
    } else if (newPitch < 0) {
      newPitch = 0;
    }
    // This check is present in every unit.
    if (newPitch > 59392) {
      newPitch = 59392;
    }
    // Bit16u assignment: truncate to 16 bits.
    pitch = newPitch & 0xFFFF;

    // FIXME: We're doing this here because that's what the CM-32L does - we should probably move this somewhere more appropriate in future.
    partial.getTVA().recalcSustain();
  }

  void _targetPitchOffsetReached() {
    // Bit32s assignment.
    currentPitchOffset = (targetPitchOffsetWithoutLFO + lfoPitchOffset)
        .toSigned(32);

    switch (phase) {
      case 3:
      case 4:
        {
          var newLFOPitchOffset =
              (part.getModulation() * partialParam.pitchLFO.modSensitivity) >>
              7;
          newLFOPitchOffset =
              (newLFOPitchOffset + partialParam.pitchLFO.depth) << 1;
          if (pitchOffsetChangePerBigTick > 0) {
            // Go in the opposite direction to last time
            newLFOPitchOffset = -newLFOPitchOffset;
          }
          // Bit16s assignment: truncate to signed 16 bits.
          lfoPitchOffset = newLFOPitchOffset.toSigned(16);
          final targetPitchOffset =
              targetPitchOffsetWithoutLFO + lfoPitchOffset;
          _setupPitchChange(
            targetPitchOffset,
            101 - partialParam.pitchLFO.rate,
          );
          _updatePitch();
          break;
        }
      case 6:
        _updatePitch();
        break;
      default:
        _nextPhase();
    }
  }

  void _nextPhase() {
    phase++;
    final envIndex = phase == 6 ? 4 : phase;

    targetPitchOffsetWithoutLFO = _calcTargetPitchOffsetWithoutLFO(
      partialParam,
      envIndex,
      partial.getPoly().getVelocity(),
    ); // pitch we'll reach at the end

    var changeDuration = partialParam.pitchEnv.time(envIndex - 1);
    changeDuration -= timeKeyfollowSubtraction;
    if (changeDuration > 0) {
      // changeDuration between 0 and 112 now
      _setupPitchChange(targetPitchOffsetWithoutLFO, changeDuration);
      _updatePitch();
    } else {
      _targetPitchOffsetReached();
    }
  }

  void _setupPitchChange(int targetPitchOffset, int changeDuration) {
    // Bit8u parameter: mask to 8 bits.
    changeDuration &= 0xFF;
    final negativeDelta = targetPitchOffset < currentPitchOffset;
    // Bit32s arithmetic.
    var pitchOffsetDelta = (targetPitchOffset - currentPitchOffset).toSigned(
      32,
    );
    if (pitchOffsetDelta > 32767 || pitchOffsetDelta < -32768) {
      pitchOffsetDelta = 32767;
    }
    if (negativeDelta) {
      pitchOffsetDelta = -pitchOffsetDelta;
    }
    // We want to maximise the number of bits of the Bit16s "pitchOffsetChangePerBigTick" we use in order to get the best possible precision later
    // Bit32u value: (x & 0xFFFF) << 16, kept in the low 32 bits.
    var absPitchOffsetDelta = ((pitchOffsetDelta & 0xFFFF) << 16) & 0xFFFFFFFF;
    final holder = <int>[absPitchOffsetDelta];
    final normalisationShifts = _normalise(holder); // FIXME: Double-check: normalisationShifts is usually between 0 and 15 here, unless the delta is 0, in which case it's 31
    absPitchOffsetDelta = holder[0];
    // Bit32u shift: value is non-negative and < 2^31 after normalise, so
    // Dart >> matches upstream's logical shift.
    absPitchOffsetDelta = (absPitchOffsetDelta >> 1) & 0xFFFFFFFF;

    changeDuration--; // changeDuration's now between 0 and 111
    final upperDuration =
        changeDuration >> 3; // upperDuration's now between 0 and 13
    shifts = normalisationShifts + upperDuration + 2;
    final divisor = _lowerDurationToDivisor[changeDuration & 7];
    // Bit32u division: absPitchOffsetDelta is a non-negative Dart int
    // holding a 32-bit value, so ~/ matches upstream unsigned division.
    var newPitchOffsetChangePerBigTick =
        ((absPitchOffsetDelta & 0xFFFF0000) ~/ divisor) >> 1; // Result now fits within 15 bits. FIXME: Check nothing's getting sign-extended incorrectly
    if (negativeDelta) {
      newPitchOffsetChangePerBigTick = -newPitchOffsetChangePerBigTick;
    }
    // Bit16s assignment: truncate to signed 16 bits.
    pitchOffsetChangePerBigTick = newPitchOffsetChangePerBigTick.toSigned(16);

    final currentBigTick = timeElapsed >> 8;
    var durationInBigTicks = divisor >> (12 - upperDuration);
    if (durationInBigTicks > 32767) {
      durationInBigTicks = 32767;
    }
    // The result of the addition may exceed 16 bits, but wrapping is fine and intended here.
    // Bit16u assignment: truncate to 16 bits.
    targetPitchOffsetReachedBigTick =
        (currentBigTick + durationInBigTicks) & 0xFFFF;
  }

  void startDecay() {
    phase = 5;
    lfoPitchOffset = 0;
    // Bit16u assignment: truncate to 16 bits.
    targetPitchOffsetReachedBigTick =
        (timeElapsed >> 8) &
        0xFFFF; // FIXME: Afaict there's no good reason for this - check
  }

  // Bit16u upstream.
  int nextPitch() {
    // We emulate MCU software timer using these counter and processTimerIncrement variables.
    // The value of NOMINAL_PROCESS_TIMER_PERIOD_SAMPLES approximates the period in samples
    // between subsequent firings of the timer that normally occur.
    // However, accurate emulation is quite complicated because the timer is not guaranteed to fire in time.
    // This makes pitch variations on real unit non-deterministic and dependent on various factors.
    if (counter == 0) {
      // Bit32u 24-bit wrap: upstream masks with 0x00FFFFFF.
      timeElapsed = (timeElapsed + processTimerIncrement) & 0x00FFFFFF;
      // This roughly emulates pitch deviations observed on real units when playing a single partial that uses TVP/LFO.
      // Deviation: upstream calls libc rand() & 3 (global, unseeded); the
      // port draws the jitter from the synth's per-instance PRNG instead
      // (see SynthContext.nextTvpJitter).
      counter =
          _nominalProcessTimerPeriodSamples +
          partial.getSynth().nextTvpJitter();
      processTimerIncrement = (processTimerTicksPerSampleX16 * counter) >> 4;
      _process();
    }
    counter--;
    return pitch;
  }

  void _process() {
    if (phase == 0) {
      _targetPitchOffsetReached();
      return;
    }
    if (phase == 5) {
      _nextPhase();
      return;
    }
    if (phase > 7) {
      _updatePitch();
      return;
    }

    // Bit16s assignment: truncate to signed 16 bits.
    var negativeBigTicksRemaining =
        ((timeElapsed >> 8) - targetPitchOffsetReachedBigTick).toSigned(16);
    if (negativeBigTicksRemaining >= 0) {
      // We've reached the time for a phase change
      _targetPitchOffsetReached();
      return;
    }
    // FIXME: Write explanation for this stuff
    // NOTE: Value of shifts may happily exceed the maximum of 31 specified for the 8095 MCU.
    // We assume the device performs a shift with the rightmost 5 bits of the counter regardless of argument size,
    // since shift instructions of any size have the same maximum.
    var rightShifts = shifts;
    if (rightShifts > 13) {
      rightShifts -= 13;
      // Arithmetic shift (Dart >> is arithmetic on negative ints), per the
      // upstream PORTABILITY NOTE. Bit16s assignment truncates to 16 bits.
      negativeBigTicksRemaining =
          (negativeBigTicksRemaining >> (rightShifts & 0x1F)).toSigned(16);
      rightShifts = 13;
    }
    // Arithmetic shift, per the upstream PORTABILITY NOTE.
    var newResult =
        (negativeBigTicksRemaining * pitchOffsetChangePerBigTick) >>
        (rightShifts & 0x1F);
    newResult += targetPitchOffsetWithoutLFO + lfoPitchOffset;
    // Bit32s assignment.
    currentPitchOffset = newResult.toSigned(32);
    _updatePitch();
  }
}
