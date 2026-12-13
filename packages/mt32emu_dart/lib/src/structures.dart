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
// Pure-Dart port of Structures.h from munt libmt32emu 2.8.4.
//
// Every packed struct below wraps a [Uint8List] (the live byte memory, as
// upstream copies sysex data directly into the packs) plus a [base] offset,
// with field accessors at the exact packed byte offsets upstream's
// `#pragma pack(1)` layout produces. All fields are unsigned bytes
// (upstream `Bit8u`) unless noted, so setters mask with `& 0xff` the way
// assignment to a C++ `Bit8u` truncates; no signed-overflow concerns arise
// for the packed structs. Host structs (ControlROM*, PCMWaveEntry,
// PatchCache) keep upstream signed `int`/`Bit16u`/`Bit32u` fields as Dart
// `int`s and are plain classes, not byte accessors.

import 'dart:typed_data';

/// Converts a sysex-padded address to a compact memory address.
/// Port of `MT32EMU_MEMADDR(x)`. Dart `int` is 64-bit while the C++
/// macro operates on 32-bit `unsigned int`; the mask makes the result
/// identical for every 32-bit input.
int memAddr(int x) =>
    (((x & 0x7f0000) >> 2) | ((x & 0x7f00) >> 1) | (x & 0x7f));

/// Converts a compact memory address to a sysex-padded address.
/// Port of `MT32EMU_SYSEXMEMADDR(x)`.
int sysexMemAddr(int x) =>
    (((x & 0x1fc000) << 2) | ((x & 0x3f80) << 1) | (x & 0x7f));

// Offsets within MemParams::System, upstream `SYSTEM_*_OFF` constants.
// The `...EndOff` values name the last byte of each array field
// (reserveSettings occupies 4..12, chanAssign occupies 13..21).
const int systemMasterTuneOff = 0; // SYSTEM_MASTER_TUNE_OFF
const int systemReverbModeOff = 1; // SYSTEM_REVERB_MODE_OFF
const int systemReverbTimeOff = 2; // SYSTEM_REVERB_TIME_OFF
const int systemReverbLevelOff = 3; // SYSTEM_REVERB_LEVEL_OFF
const int systemReserveSettingsStartOff =
    4; // SYSTEM_RESERVE_SETTINGS_START_OFF
const int systemReserveSettingsEndOff = 12; // SYSTEM_RESERVE_SETTINGS_END_OFF
const int systemChanAssignStartOff = 13; // SYSTEM_CHAN_ASSIGN_START_OFF
const int systemChanAssignEndOff = 21; // SYSTEM_CHAN_ASSIGN_END_OFF
const int systemMasterVolOff = 22; // SYSTEM_MASTER_VOL_OFF

void _checkIndex(int i, int length) {
  if (i < 0 || i >= length) {
    throw RangeError.range(i, 0, length - 1, 'index');
  }
}

Uint8List _checkMem(Uint8List mem, int base, int size) {
  if (base < 0 || base + size > mem.length) {
    throw RangeError('offset $base size $size exceeds ${mem.length}');
  }
  return mem;
}

/// Port of `TimbreParam::CommonParam` (14 bytes).
final class CommonParam {
  static const int size = 14;
  static const int nameLength = 10;

  final Uint8List mem;
  final int base;

  CommonParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  /// `char name[10]`, ASCII, trimmed at the first NUL on read.
  String get name {
    final buf = StringBuffer();
    for (var i = 0; i < nameLength; i++) {
      final b = mem[base + i];
      if (b == 0) break;
      buf.writeCharCode(b);
    }
    return buf.toString();
  }

  /// Pads with NUL / truncates to exactly 10 bytes. Non-ASCII code units
  /// are masked to a byte, matching upstream's raw `memcpy` of the field.
  set name(String value) {
    for (var i = 0; i < nameLength; i++) {
      mem[base + i] = i < value.length ? value.codeUnitAt(i) & 0xff : 0;
    }
  }

  int get partialStructure12 => mem[base + 10]; // 0-12 (1-13)
  set partialStructure12(int v) => mem[base + 10] = v & 0xff;

  int get partialStructure34 => mem[base + 11]; // 0-12 (1-13)
  set partialStructure34(int v) => mem[base + 11] = v & 0xff;

  int get partialMute => mem[base + 12]; // 0-15 (0000-1111)
  set partialMute(int v) => mem[base + 12] = v & 0xff;

  int get noSustain => mem[base + 13]; // ENV MODE 0-1
  set noSustain(int v) => mem[base + 13] = v & 0xff;
}

/// Port of `TimbreParam::PartialParam::WGParam` (8 bytes).
final class WGParam {
  static const int size = 8;

  final Uint8List mem;
  final int base;

  WGParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get pitchCoarse => mem[base + 0]; // 0-96
  set pitchCoarse(int v) => mem[base + 0] = v & 0xff;

  int get pitchFine => mem[base + 1]; // 0-100 (-50 to +50 cents)
  set pitchFine(int v) => mem[base + 1] = v & 0xff;

  int get pitchKeyfollow => mem[base + 2]; // 0-16
  set pitchKeyfollow(int v) => mem[base + 2] = v & 0xff;

  int get pitchBenderEnabled => mem[base + 3]; // 0-1
  set pitchBenderEnabled(int v) => mem[base + 3] = v & 0xff;

  int get waveform => mem[base + 4]; // MT-32: 0-1; LAPC-I: 0-3
  set waveform(int v) => mem[base + 4] = v & 0xff;

  int get pcmWave => mem[base + 5]; // 0-127 (1-128)
  set pcmWave(int v) => mem[base + 5] = v & 0xff;

  int get pulseWidth => mem[base + 6]; // 0-100
  set pulseWidth(int v) => mem[base + 6] = v & 0xff;

  int get pulseWidthVeloSensitivity => mem[base + 7]; // 0-14 (-7..+7)
  set pulseWidthVeloSensitivity(int v) => mem[base + 7] = v & 0xff;
}

/// Port of `TimbreParam::PartialParam::PitchEnvParam` (12 bytes).
final class PitchEnvParam {
  static const int size = 12;
  static const int timeLength = 4;
  static const int levelLength = 5;

  final Uint8List mem;
  final int base;

  PitchEnvParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get depth => mem[base + 0]; // 0-10
  set depth(int v) => mem[base + 0] = v & 0xff;

  int get veloSensitivity => mem[base + 1]; // 0-100
  set veloSensitivity(int v) => mem[base + 1] = v & 0xff;

  int get timeKeyfollow => mem[base + 2]; // 0-4
  set timeKeyfollow(int v) => mem[base + 2] = v & 0xff;

  /// `time[4]` element accessor (offset 3+i), 0-100.
  int time(int i) {
    _checkIndex(i, timeLength);
    return mem[base + 3 + i];
  }

  void setTime(int i, int v) {
    _checkIndex(i, timeLength);
    mem[base + 3 + i] = v & 0xff;
  }

  /// `level[5]` element accessor (offset 7+i), 0-100 (-50..+50);
  /// [3] is sustain level, [4] is end level.
  int level(int i) {
    _checkIndex(i, levelLength);
    return mem[base + 7 + i];
  }

  void setLevel(int i, int v) {
    _checkIndex(i, levelLength);
    mem[base + 7 + i] = v & 0xff;
  }
}

/// Port of `TimbreParam::PartialParam::PitchLFOParam` (3 bytes).
final class PitchLFOParam {
  static const int size = 3;

  final Uint8List mem;
  final int base;

  PitchLFOParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get rate => mem[base + 0]; // 0-100
  set rate(int v) => mem[base + 0] = v & 0xff;

  int get depth => mem[base + 1]; // 0-100
  set depth(int v) => mem[base + 1] = v & 0xff;

  int get modSensitivity => mem[base + 2]; // 0-100
  set modSensitivity(int v) => mem[base + 2] = v & 0xff;
}

/// Port of `TimbreParam::PartialParam::TVFParam` (18 bytes).
final class TVFParam {
  static const int size = 18;
  static const int envTimeLength = 5;
  static const int envLevelLength = 4;

  final Uint8List mem;
  final int base;

  TVFParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get cutoff => mem[base + 0]; // 0-100
  set cutoff(int v) => mem[base + 0] = v & 0xff;

  int get resonance => mem[base + 1]; // 0-30
  set resonance(int v) => mem[base + 1] = v & 0xff;

  int get keyfollow => mem[base + 2];
  set keyfollow(int v) => mem[base + 2] = v & 0xff;

  int get biasPoint => mem[base + 3]; // 0-127
  set biasPoint(int v) => mem[base + 3] = v & 0xff;

  int get biasLevel => mem[base + 4]; // 0-14 (-7..+7)
  set biasLevel(int v) => mem[base + 4] = v & 0xff;

  int get envDepth => mem[base + 5]; // 0-100
  set envDepth(int v) => mem[base + 5] = v & 0xff;

  int get envVeloSensitivity => mem[base + 6]; // 0-100
  set envVeloSensitivity(int v) => mem[base + 6] = v & 0xff;

  int get envDepthKeyfollow => mem[base + 7]; // 0-4
  set envDepthKeyfollow(int v) => mem[base + 7] = v & 0xff;

  int get envTimeKeyfollow => mem[base + 8]; // 0-4
  set envTimeKeyfollow(int v) => mem[base + 8] = v & 0xff;

  /// `envTime[5]` element accessor (offset 9+i), 0-100.
  int envTime(int i) {
    _checkIndex(i, envTimeLength);
    return mem[base + 9 + i];
  }

  void setEnvTime(int i, int v) {
    _checkIndex(i, envTimeLength);
    mem[base + 9 + i] = v & 0xff;
  }

  /// `envLevel[4]` element accessor (offset 14+i), 0-100;
  /// [3] is sustain level.
  int envLevel(int i) {
    _checkIndex(i, envLevelLength);
    return mem[base + 14 + i];
  }

  void setEnvLevel(int i, int v) {
    _checkIndex(i, envLevelLength);
    mem[base + 14 + i] = v & 0xff;
  }
}

/// Port of `TimbreParam::PartialParam::TVAParam` (17 bytes).
final class TVAParam {
  static const int size = 17;
  static const int envTimeLength = 5;
  static const int envLevelLength = 4;

  final Uint8List mem;
  final int base;

  TVAParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get level => mem[base + 0]; // 0-100
  set level(int v) => mem[base + 0] = v & 0xff;

  int get veloSensitivity => mem[base + 1]; // 0-100
  set veloSensitivity(int v) => mem[base + 1] = v & 0xff;

  int get biasPoint1 => mem[base + 2]; // 0-127
  set biasPoint1(int v) => mem[base + 2] = v & 0xff;

  int get biasLevel1 => mem[base + 3]; // 0-12 (-12..0)
  set biasLevel1(int v) => mem[base + 3] = v & 0xff;

  int get biasPoint2 => mem[base + 4]; // 0-127
  set biasPoint2(int v) => mem[base + 4] = v & 0xff;

  int get biasLevel2 => mem[base + 5]; // 0-12 (-12..0)
  set biasLevel2(int v) => mem[base + 5] = v & 0xff;

  int get envTimeKeyfollow => mem[base + 6]; // 0-4
  set envTimeKeyfollow(int v) => mem[base + 6] = v & 0xff;

  int get envTimeVeloSensitivity => mem[base + 7]; // 0-4
  set envTimeVeloSensitivity(int v) => mem[base + 7] = v & 0xff;

  /// `envTime[5]` element accessor (offset 8+i), 0-100.
  int envTime(int i) {
    _checkIndex(i, envTimeLength);
    return mem[base + 8 + i];
  }

  void setEnvTime(int i, int v) {
    _checkIndex(i, envTimeLength);
    mem[base + 8 + i] = v & 0xff;
  }

  /// `envLevel[4]` element accessor (offset 13+i), 0-100;
  /// [3] is sustain level.
  int envLevel(int i) {
    _checkIndex(i, envLevelLength);
    return mem[base + 13 + i];
  }

  void setEnvLevel(int i, int v) {
    _checkIndex(i, envLevelLength);
    mem[base + 13 + i] = v & 0xff;
  }
}

/// Port of `TimbreParam::PartialParam` (58 bytes):
/// wg 0..7, pitchEnv 8..19, pitchLFO 20..22, tvf 23..40, tva 41..57.
final class PartialParam {
  static const int size = 58;

  final Uint8List mem;
  final int base;

  PartialParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  WGParam get wg => WGParam(mem, base + 0);
  PitchEnvParam get pitchEnv => PitchEnvParam(mem, base + 8);
  PitchLFOParam get pitchLFO => PitchLFOParam(mem, base + 20);
  TVFParam get tvf => TVFParam(mem, base + 23);
  TVAParam get tva => TVAParam(mem, base + 41);
}

/// Port of `TimbreParam` (246 bytes): common 0..13, then 4 partials of
/// 58 bytes each at 14, 72, 130, 188.
final class TimbreParam {
  static const int size = CommonParam.size + 4 * PartialParam.size; // 246
  static const int partialCount = 4;

  final Uint8List mem;
  final int base;

  TimbreParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  CommonParam get common => CommonParam(mem, base + 0);

  /// `partial[4]` element accessor (offset 14 + 58*i).
  PartialParam partial(int i) {
    _checkIndex(i, partialCount);
    return PartialParam(mem, base + CommonParam.size + PartialParam.size * i);
  }
}

/// Port of `PatchParam` (8 bytes).
final class PatchParam {
  static const int size = 8;

  final Uint8List mem;
  final int base;

  PatchParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get timbreGroup => mem[base + 0]; // 0-3 (A, B, Memory, Rhythm)
  set timbreGroup(int v) => mem[base + 0] = v & 0xff;

  int get timbreNum => mem[base + 1]; // 0-63
  set timbreNum(int v) => mem[base + 1] = v & 0xff;

  int get keyShift => mem[base + 2]; // 0-48 (-24..+24 semitones)
  set keyShift(int v) => mem[base + 2] = v & 0xff;

  int get fineTune => mem[base + 3]; // 0-100 (-50..+50 cents)
  set fineTune(int v) => mem[base + 3] = v & 0xff;

  int get benderRange => mem[base + 4]; // 0-24
  set benderRange(int v) => mem[base + 4] = v & 0xff;

  int get assignMode => mem[base + 5]; // 0-3 (POLY1..POLY4)
  set assignMode(int v) => mem[base + 5] = v & 0xff;

  int get reverbSwitch => mem[base + 6]; // 0-1
  set reverbSwitch(int v) => mem[base + 6] = v & 0xff;

  int get dummy => mem[base + 7];
  set dummy(int v) => mem[base + 7] = v & 0xff;
}

/// Port of `MemParams::PatchTemp` (16 bytes).
final class PatchTemp {
  static const int size = 16;
  static const int dummyvLength = 6;

  final Uint8List mem;
  final int base;

  PatchTemp(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  PatchParam get patch => PatchParam(mem, base + 0);

  int get outputLevel => mem[base + 8]; // 0-100
  set outputLevel(int v) => mem[base + 8] = v & 0xff;

  int get panpot => mem[base + 9]; // 0-14 (R-L)
  set panpot(int v) => mem[base + 9] = v & 0xff;

  /// `dummyv[6]` element accessor (offset 10+i).
  int dummyv(int i) {
    _checkIndex(i, dummyvLength);
    return mem[base + 10 + i];
  }

  void setDummyv(int i, int v) {
    _checkIndex(i, dummyvLength);
    mem[base + 10 + i] = v & 0xff;
  }
}

/// Port of `MemParams::RhythmTemp` (4 bytes).
final class RhythmTemp {
  static const int size = 4;

  final Uint8List mem;
  final int base;

  RhythmTemp(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get timbre => mem[base + 0]; // 0-94; LAPC-I: 0-127
  set timbre(int v) => mem[base + 0] = v & 0xff;

  int get outputLevel => mem[base + 1]; // 0-100
  set outputLevel(int v) => mem[base + 1] = v & 0xff;

  int get panpot => mem[base + 2]; // 0-14 (R-L)
  set panpot(int v) => mem[base + 2] = v & 0xff;

  int get reverbSwitch => mem[base + 3]; // 0-1
  set reverbSwitch(int v) => mem[base + 3] = v & 0xff;
}

/// Port of `MemParams::System` (23 bytes).
final class SystemParam {
  static const int size = 23;
  static const int reserveSettingsLength = 9;
  static const int chanAssignLength = 9;

  final Uint8List mem;
  final int base;

  SystemParam(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get masterTune => mem[base + systemMasterTuneOff]; // 0-127
  set masterTune(int v) => mem[base + systemMasterTuneOff] = v & 0xff;

  int get reverbMode => mem[base + systemReverbModeOff]; // 0-3
  set reverbMode(int v) => mem[base + systemReverbModeOff] = v & 0xff;

  int get reverbTime => mem[base + systemReverbTimeOff]; // 0-7 (1-8)
  set reverbTime(int v) => mem[base + systemReverbTimeOff] = v & 0xff;

  int get reverbLevel => mem[base + systemReverbLevelOff]; // 0-7 (1-8)
  set reverbLevel(int v) => mem[base + systemReverbLevelOff] = v & 0xff;

  /// `reserveSettings[9]` element accessor (offset 4+i), 0-32.
  int reserveSettings(int i) {
    _checkIndex(i, reserveSettingsLength);
    return mem[base + systemReserveSettingsStartOff + i];
  }

  void setReserveSettings(int i, int v) {
    _checkIndex(i, reserveSettingsLength);
    mem[base + systemReserveSettingsStartOff + i] = v & 0xff;
  }

  /// `chanAssign[9]` element accessor (offset 13+i), 0-16 (1-16, OFF).
  int chanAssign(int i) {
    _checkIndex(i, chanAssignLength);
    return mem[base + systemChanAssignStartOff + i];
  }

  void setChanAssign(int i, int v) {
    _checkIndex(i, chanAssignLength);
    mem[base + systemChanAssignStartOff + i] = v & 0xff;
  }

  int get masterVol => mem[base + systemMasterVolOff]; // 0-100
  set masterVol(int v) => mem[base + systemMasterVolOff] = v & 0xff;
}

/// Port of `MemParams::PaddedTimbre` (256 bytes): a TimbreParam plus
/// 10 padding bytes, so each bank timbre occupies a 256-byte slot.
final class PaddedTimbre {
  static const int size = TimbreParam.size + 10; // 256
  static const int paddingLength = 10;

  final Uint8List mem;
  final int base;

  PaddedTimbre(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  TimbreParam get timbre => TimbreParam(mem, base + 0);

  /// `padding[10]` element accessor (offset 246+i).
  int padding(int i) {
    _checkIndex(i, paddingLength);
    return mem[base + TimbreParam.size + i];
  }

  void setPadding(int i, int v) {
    _checkIndex(i, paddingLength);
    mem[base + TimbreParam.size + i] = v & 0xff;
  }
}

/// Port of `MemParams` (69035 bytes). Field order and offsets:
/// patchTemp[9] @0, rhythmTemp[85] @144, timbreTemp[8] @484,
/// patches[128] @2452, timbres[256] @3476, system @69012.
/// Note the sysex regions are not contiguous in address space; upstream
/// reaches each sub-object through its own MemoryRegion (memory_region.dart).
final class MemParams {
  static const int patchTempCount = 9;
  static const int rhythmTempCount = 85;
  static const int timbreTempCount = 8;
  static const int patchesCount = 128;
  // Group A, Group B, Memory, Rhythm: 64 + 64 + 64 + 64.
  static const int timbresCount = 256;

  static const int patchTempOffset = 0;
  static const int rhythmTempOffset =
      patchTempOffset + patchTempCount * PatchTemp.size; // 144
  static const int timbreTempOffset =
      rhythmTempOffset + rhythmTempCount * RhythmTemp.size; // 484
  static const int patchesOffset =
      timbreTempOffset + timbreTempCount * TimbreParam.size; // 2452
  static const int timbresOffset =
      patchesOffset + patchesCount * PatchParam.size; // 3476
  static const int systemOffset =
      timbresOffset + timbresCount * PaddedTimbre.size; // 69012

  static const int size = systemOffset + SystemParam.size; // 69035

  final Uint8List mem;
  final int base;

  MemParams(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  PatchTemp patchTemp(int i) {
    _checkIndex(i, patchTempCount);
    return PatchTemp(mem, base + patchTempOffset + PatchTemp.size * i);
  }

  RhythmTemp rhythmTemp(int i) {
    _checkIndex(i, rhythmTempCount);
    return RhythmTemp(mem, base + rhythmTempOffset + RhythmTemp.size * i);
  }

  TimbreParam timbreTemp(int i) {
    _checkIndex(i, timbreTempCount);
    return TimbreParam(mem, base + timbreTempOffset + TimbreParam.size * i);
  }

  PatchParam patches(int i) {
    _checkIndex(i, patchesCount);
    return PatchParam(mem, base + patchesOffset + PatchParam.size * i);
  }

  PaddedTimbre timbres(int i) {
    _checkIndex(i, timbresCount);
    return PaddedTimbre(mem, base + timbresOffset + PaddedTimbre.size * i);
  }

  SystemParam get system => SystemParam(mem, base + systemOffset);
}

/// Port of `SoundGroup` (14 bytes; upstream table entries are 14 bytes).
final class SoundGroup {
  static const int size = 14;
  static const int nameLength = 9;

  final Uint8List mem;
  final int base;

  SoundGroup(this.mem, this.base) {
    _checkMem(mem, base, size);
  }

  int get timbreNumberTableAddrLow => mem[base + 0];
  set timbreNumberTableAddrLow(int v) => mem[base + 0] = v & 0xff;

  int get timbreNumberTableAddrHigh => mem[base + 1];
  set timbreNumberTableAddrHigh(int v) => mem[base + 1] = v & 0xff;

  int get displayPosition => mem[base + 2];
  set displayPosition(int v) => mem[base + 2] = v & 0xff;

  /// `name[9]` element accessor (offset 3+i).
  int nameByte(int i) {
    _checkIndex(i, nameLength);
    return mem[base + 3 + i];
  }

  void setNameByte(int i, int v) {
    _checkIndex(i, nameLength);
    mem[base + 3 + i] = v & 0xff;
  }

  /// The 9 name bytes as ASCII, trimmed at the first NUL.
  String get name {
    final buf = StringBuffer();
    for (var i = 0; i < nameLength; i++) {
      final b = mem[base + 3 + i];
      if (b == 0) break;
      buf.writeCharCode(b);
    }
    return buf.toString();
  }

  set name(String value) {
    for (var i = 0; i < nameLength; i++) {
      mem[base + 3 + i] = i < value.length ? value.codeUnitAt(i) & 0xff : 0;
    }
  }

  int get timbreCount => mem[base + 12];
  set timbreCount(int v) => mem[base + 12] = v & 0xff;

  int get pad => mem[base + 13];
  set pad(int v) => mem[base + 13] = v & 0xff;
}

// ---------------------------------------------------------------------------
// Host structs from Structures.h (not packed memory): plain Dart classes.
// Upstream 1-bit bitfields become bools; `Bit16u`/`Bit32u` become `int`.
// ---------------------------------------------------------------------------

/// Port of `ControlROMFeatureSet`.
final class ControlROMFeatureSet {
  bool quirkBasePitchOverflow;
  bool quirkPitchEnvelopeOverflow;
  bool quirkRingModulationNoMix;
  bool quirkTVAZeroEnvLevels;
  bool quirkPanMult;
  bool quirkKeyShift;
  bool quirkTVFBaseCutoffLimit;
  bool quirkFastPitchChanges;
  bool quirkDisplayCustomMessagePriority;
  bool oldMT32DisplayFeatures;
  bool newGenNoteCancellation;

  // Features below don't actually depend on control ROM version.
  bool defaultReverbMT32Compatible;
  bool oldMT32AnalogLPF;

  ControlROMFeatureSet({
    this.quirkBasePitchOverflow = false,
    this.quirkPitchEnvelopeOverflow = false,
    this.quirkRingModulationNoMix = false,
    this.quirkTVAZeroEnvLevels = false,
    this.quirkPanMult = false,
    this.quirkKeyShift = false,
    this.quirkTVFBaseCutoffLimit = false,
    this.quirkFastPitchChanges = false,
    this.quirkDisplayCustomMessagePriority = false,
    this.oldMT32DisplayFeatures = false,
    this.newGenNoteCancellation = false,
    this.defaultReverbMT32Compatible = false,
    this.oldMT32AnalogLPF = false,
  });
}

/// Port of `ControlROMMap`. Upstream stores a reference to the feature
/// set; here it is a plain field. All `Bit16u` fields are `int`.
final class ControlROMMap {
  String shortName;
  ControlROMFeatureSet featureSet;
  int pcmTable; // 4 * pcmCount bytes
  int pcmCount;
  int timbreAMap; // 128 bytes
  int timbreAOffset;
  bool timbreACompressed;
  int timbreBMap; // 128 bytes
  int timbreBOffset;
  bool timbreBCompressed;
  int timbreRMap; // 2 * timbreRCount bytes
  int timbreRCount;
  int rhythmSettings; // 4 * rhythmSettingsCount bytes
  int rhythmSettingsCount;
  int reserveSettings; // 9 bytes
  int panSettings; // 8 bytes
  int programSettings; // 8 bytes
  int rhythmMaxTable; // 4 bytes
  int patchMaxTable; // 16 bytes
  int systemMaxTable; // 23 bytes
  int timbreMaxTable; // 72 bytes
  int soundGroupsTable; // 14 bytes each entry
  int soundGroupsCount;
  int startupMessage; // 20 characters + NULL terminator
  int sysexErrorMessage; // 20 characters + NULL terminator

  ControlROMMap({
    this.shortName = '',
    ControlROMFeatureSet? featureSet,
    this.pcmTable = 0,
    this.pcmCount = 0,
    this.timbreAMap = 0,
    this.timbreAOffset = 0,
    this.timbreACompressed = false,
    this.timbreBMap = 0,
    this.timbreBOffset = 0,
    this.timbreBCompressed = false,
    this.timbreRMap = 0,
    this.timbreRCount = 0,
    this.rhythmSettings = 0,
    this.rhythmSettingsCount = 0,
    this.reserveSettings = 0,
    this.panSettings = 0,
    this.programSettings = 0,
    this.rhythmMaxTable = 0,
    this.patchMaxTable = 0,
    this.systemMaxTable = 0,
    this.timbreMaxTable = 0,
    this.soundGroupsTable = 0,
    this.soundGroupsCount = 0,
    this.startupMessage = 0,
    this.sysexErrorMessage = 0,
  }) : featureSet = featureSet ?? ControlROMFeatureSet();
}

/// Port of `ControlROMPCMStruct` (host struct in upstream, not packed).
final class ControlROMPCMStruct {
  int pos;
  int len;
  int pitchLSB;
  int pitchMSB;

  ControlROMPCMStruct({
    this.pos = 0,
    this.len = 0,
    this.pitchLSB = 0,
    this.pitchMSB = 0,
  });
}

/// Port of `PCMWaveEntry`. Upstream's `ControlROMPCMStruct*` becomes a
/// nullable reference.
final class PCMWaveEntry {
  int addr; // Bit32u
  int len; // Bit32u
  bool loop;
  ControlROMPCMStruct? controlROMPCMStruct;

  PCMWaveEntry({
    this.addr = 0,
    this.len = 0,
    this.loop = false,
    this.controlROMPCMStruct,
  });
}

/// Port of `PatchCache`: a per-partial, pre-processed combination of
/// timbre and patch/rhythm settings. Upstream's by-value `srcPartial`
/// copy becomes a [PartialParam] accessor backed by its own buffer, and
/// the `partialParam` pointer becomes a nullable accessor pointing into
/// live memory.
final class PatchCache {
  bool playPartial;
  bool pcmPartial;
  int pcm; // signed int upstream
  int waveform; // Bit8u

  int structureMix; // Bit32u
  int structurePosition; // signed int upstream
  int structurePair; // signed int upstream

  // Common to all partials in the timbre.
  bool dirty;
  int partialCount; // Bit32u
  bool sustain;
  bool reverb;

  PartialParam srcPartial;
  PartialParam? partialParam;

  PatchCache({
    this.playPartial = false,
    this.pcmPartial = false,
    this.pcm = 0,
    this.waveform = 0,
    this.structureMix = 0,
    this.structurePosition = 0,
    this.structurePair = 0,
    this.dirty = false,
    this.partialCount = 0,
    this.sustain = false,
    this.reverb = false,
    required this.srcPartial,
    this.partialParam,
  });
}
