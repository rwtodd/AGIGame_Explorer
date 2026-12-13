import 'dart:typed_data';

import 'package:mt32emu_dart/src/memory_region.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:test/test.dart';

void main() {
  test('addresses, entry sizes and counts from MemoryRegion.h', () {
    final mem = Uint8List(1024);
    expect(PatchTempMemoryRegion(mem, null).startAddr, memAddr(0x030000));
    expect(PatchTempMemoryRegion(mem, null).entrySize, PatchTemp.size);
    expect(PatchTempMemoryRegion(mem, null).entries, 9);
    expect(RhythmTempMemoryRegion(mem, null).startAddr, memAddr(0x030110));
    expect(RhythmTempMemoryRegion(mem, null).entries, 85);
    expect(TimbreTempMemoryRegion(mem, null).entrySize, TimbreParam.size);
    expect(TimbreTempMemoryRegion(mem, null).entries, 8);
    expect(PatchesMemoryRegion(mem, null).entries, 128);
    expect(TimbresMemoryRegion(mem, null).entrySize, PaddedTimbre.size);
    expect(TimbresMemoryRegion(mem, null).entries, 64);
    expect(SystemMemoryRegion(mem, null).entrySize, SystemParam.size);
    expect(DisplayMemoryRegion().entrySize, 0x4013);
    expect(DisplayMemoryRegion().isReadable(), isFalse);
    expect(ResetMemoryRegion().entrySize, 0x3fff);
  });

  test('region arithmetic', () {
    final r = TimbreTempMemoryRegion(Uint8List(4096), null);
    final start = r.startAddr;
    expect(r.regionEnd(), start + 8 * TimbreParam.size);
    expect(r.contains(start), isTrue);
    expect(r.contains(start + 8 * TimbreParam.size - 1), isTrue);
    expect(r.contains(start + 8 * TimbreParam.size), isFalse);
    expect(r.contains(start - 1), isFalse);
    expect(r.offset(start + 300), 300);
    expect(r.firstTouched(start + 300), 1);
    expect(r.firstTouchedOffset(start + 300), 54);
    expect(r.lastTouched(start + 300, 10), 1);
    expect(r.getClampedLen(start + 10, 5), 5);
    expect(r.next(start + 10, 5), 0);
    expect(r.next(r.regionEnd() - 2, 5), 2);
  });

  test('write clamps to max table; max 0 is write-protected unless init', () {
    final mem = Uint8List(64);
    final max = Uint8List.fromList([10, 0, 0xff]);
    final r = MemoryRegion(mem, max, MemoryRegionType.system, 0, 3, 4);
    r.write(0, 0, Uint8List.fromList([200, 7, 42]), 3);
    expect(mem[0], 10); // clamped
    expect(mem[1], 0); // write-protected (max 0, not init)
    expect(mem[2], 42); // under max
    r.write(0, 1, Uint8List.fromList([7]), 1, init: true);
    expect(mem[1], 0); // init: max 0 is literal, writes clamped 0
    r.write(0, 1, Uint8List.fromList([0]), 1, init: true);
    expect(mem[1], 0);
    // Entry 1 reuses the same per-entry max row (off % entrySize).
    r.write(1, 0, Uint8List.fromList([200]), 1);
    expect(mem[3], 10);
  });

  test('read copies and clamps at region end', () {
    final mem = Uint8List.fromList(List.generate(12, (i) => i));
    final r = MemoryRegion(mem, null, MemoryRegionType.patches, 0, 3, 4);
    final dst = Uint8List(8);
    r.read(1, 2, dst, 4);
    expect(dst.sublist(0, 4), [5, 6, 7, 8]);
    final tail = Uint8List(8);
    r.read(3, 2, tail, 8); // only 1 byte remains in region
    expect(tail[0], 11);
    expect(tail[1], 0);
  });

  test('realMemoryBase/maxTableBase alias into larger buffers', () {
    final mem = Uint8List(128);
    final rom = Uint8List(64)..[40] = 9;
    final r = MemoryRegion(
      mem,
      rom,
      MemoryRegionType.patches,
      0,
      4,
      2,
      realMemoryBase: 100,
      maxTableBase: 40,
    );
    r.write(0, 0, Uint8List.fromList([200]), 1);
    expect(mem[100], 9);
    expect(r.getMaxValue(0), 9);
    expect(r.getMaxValue(4), 9); // wraps per entry
  });

  test('null max table means 0xFF; unreadable regions drop IO', () {
    final r = DisplayMemoryRegion();
    expect(r.getMaxValue(0), 0xff);
    final dst = Uint8List(4);
    r.read(0, 0, dst, 4);
    expect(dst, [0, 0, 0, 0]);
    r.write(0, 0, Uint8List.fromList([1, 2]), 2); // must not throw
  });
}
