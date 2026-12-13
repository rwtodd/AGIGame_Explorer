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
// Pure-Dart port of MemoryRegion.h (plus MemoryRegion::read/write
// from Synth.cpp) from munt libmt32emu 2.8.4.
//
// Upstream stores raw pointers into the packed MemParams bytes and
// into control-ROM max tables. Here, [realMemory]/[maxTable] are
// [Uint8List]s plus base offsets into them, which models the same
// aliasing without pointers.

import 'dart:typed_data';

import 'structures.dart';

/// Port of `MemoryRegionType`.
enum MemoryRegionType {
  patchTemp, // MR_PatchTemp
  rhythmTemp, // MR_RhythmTemp
  timbreTemp, // MR_TimbreTemp
  patches, // MR_Patches
  timbres, // MR_Timbres
  system, // MR_System
  display, // MR_Display
  reset, // MR_Reset
}

/// Port of `MemoryRegion`.
base class MemoryRegion {
  /// Live memory backing this region, or null for display/reset.
  final Uint8List? realMemory;

  /// Offset of this region's first byte inside [realMemory].
  final int realMemoryBase;

  /// Per-entry max-value table (control ROM), or null for no limits.
  final Uint8List? maxTable;

  /// Offset of this region's max table inside [maxTable].
  final int maxTableBase;

  final MemoryRegionType type;
  final int startAddr;
  final int entrySize;
  final int entries;

  const MemoryRegion(
    this.realMemory,
    this.maxTable,
    this.type,
    this.startAddr,
    this.entrySize,
    this.entries, {
    this.realMemoryBase = 0,
    this.maxTableBase = 0,
  });

  int lastTouched(int addr, int len) => (offset(addr) + len - 1) ~/ entrySize;
  int firstTouchedOffset(int addr) => offset(addr) % entrySize;
  int firstTouched(int addr) => offset(addr) ~/ entrySize;
  int regionEnd() => startAddr + entrySize * entries;
  bool contains(int addr) => addr >= startAddr && addr < regionEnd();
  int offset(int addr) => addr - startAddr;

  int getClampedLen(int addr, int len) =>
      addr + len > regionEnd() ? regionEnd() - addr : len;

  int next(int addr, int len) =>
      addr + len > regionEnd() ? regionEnd() - addr : 0;

  int getMaxValue(int off) {
    final table = maxTable;
    if (table == null) return 0xff;
    return table[maxTableBase + (off % entrySize)];
  }

  bool isReadable() => realMemory != null;

  /// Port of `MemoryRegion::read` (Synth.cpp). Upstream debug output
  /// for out-of-bounds calls is omitted; behavior (silent return /
  /// clamped copy) is preserved, and a Dart-side total-offset clamp
  /// replaces reading past the region in cases upstream's
  /// `off`-only checks would let through.
  void read(int entry, int off, Uint8List dst, int len, {int dstBase = 0}) {
    var effectiveOff = entry * entrySize + off;
    final regionSize = entrySize * entries;
    if (off > regionSize - 1) return;
    var effectiveLen = len;
    if (off + effectiveLen > regionSize) {
      effectiveLen = regionSize - off;
    }
    if (effectiveOff >= regionSize) return;
    if (effectiveOff + effectiveLen > regionSize) {
      effectiveLen = regionSize - effectiveOff;
    }
    final src = realMemory;
    if (src == null || effectiveLen <= 0) return;
    dst.setRange(
      dstBase,
      dstBase + effectiveLen,
      src,
      realMemoryBase + effectiveOff,
    );
  }

  /// Port of `MemoryRegion::write` (Synth.cpp), including max-table
  /// clamping: a max value of 0 means write-protected unless [init]
  /// is true, in which case 0 is the literal maximum. Debug output
  /// is omitted; see [read] for the bounds note.
  void write(
    int entry,
    int off,
    Uint8List src,
    int len, {
    int srcBase = 0,
    bool init = false,
  }) {
    var memOff = entry * entrySize + off;
    final regionSize = entrySize * entries;
    if (off > regionSize - 1) return;
    var effectiveLen = len;
    if (off + effectiveLen > regionSize) {
      effectiveLen = regionSize - off;
    }
    if (memOff + effectiveLen > regionSize) {
      effectiveLen = regionSize - memOff;
    }
    final dest = realMemory;
    if (dest == null || effectiveLen <= 0) return;
    for (var i = 0; i < effectiveLen; i++) {
      var desiredValue = src[srcBase + i];
      final maxValue = getMaxValue(memOff);
      if (maxValue != 0 || init) {
        if (desiredValue > maxValue) desiredValue = maxValue;
        dest[realMemoryBase + memOff] = desiredValue;
      }
      memOff++;
    }
  }
}

final class PatchTempMemoryRegion extends MemoryRegion {
  PatchTempMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.patchTemp,
         memAddr(0x030000),
         PatchTemp.size,
         MemParams.patchTempCount,
       );
}

final class RhythmTempMemoryRegion extends MemoryRegion {
  RhythmTempMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.rhythmTemp,
         memAddr(0x030110),
         RhythmTemp.size,
         MemParams.rhythmTempCount,
       );
}

final class TimbreTempMemoryRegion extends MemoryRegion {
  TimbreTempMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.timbreTemp,
         memAddr(0x040000),
         TimbreParam.size,
         MemParams.timbreTempCount,
       );
}

final class PatchesMemoryRegion extends MemoryRegion {
  PatchesMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.patches,
         memAddr(0x050000),
         PatchParam.size,
         MemParams.patchesCount,
       );
}

final class TimbresMemoryRegion extends MemoryRegion {
  TimbresMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.timbres,
         memAddr(0x080000),
         PaddedTimbre.size,
         64,
       );
}

final class SystemMemoryRegion extends MemoryRegion {
  SystemMemoryRegion(
    Uint8List? realMemory,
    Uint8List? maxTable, {
    super.realMemoryBase,
    super.maxTableBase,
  }) : super(
         realMemory,
         maxTable,
         MemoryRegionType.system,
         memAddr(0x100000),
         SystemParam.size,
         1,
       );
}

/// Upstream passes null memory: display strings cannot be read back.
/// The entry size permits a 20-byte message at old-gen address
/// 0x207F7F.
final class DisplayMemoryRegion extends MemoryRegion {
  DisplayMemoryRegion()
    : super(null, null, MemoryRegionType.display, memAddr(0x200000), 0x4013, 1);
}

final class ResetMemoryRegion extends MemoryRegion {
  ResetMemoryRegion()
    : super(null, null, MemoryRegionType.reset, memAddr(0x7f0000), 0x3fff, 1);
}
