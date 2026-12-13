import 'dart:typed_data';

import 'package:mt32emu_dart/src/structures.dart';
import 'package:test/test.dart';

// Independent packed-layout offsets (computed from Structures.h by hand,
// not imported from the implementation):
//   CommonParam 14 | partial = wg 8 + pitchEnv 12 + pitchLFO 3 + tvf 18
//   + tva 17 = 58 | TimbreParam = 14 + 4*58 = 246.
const int kCommon = 14;
const int kPartial = 58;
const int kTimbre = 246;

int partialBase(int i) => kCommon + kPartial * i;

void main() {
  group('struct sizes', () {
    test('packed sizes', () {
      expect(CommonParam.size, 14);
      expect(WGParam.size, 8);
      expect(PitchEnvParam.size, 12);
      expect(PitchLFOParam.size, 3);
      expect(TVFParam.size, 18);
      expect(TVAParam.size, 17);
      expect(PartialParam.size, 58);
      expect(TimbreParam.size, 246);
      expect(PatchParam.size, 8);
      expect(PatchTemp.size, 16);
      expect(RhythmTemp.size, 4);
      expect(SystemParam.size, 23);
      expect(PaddedTimbre.size, 256);
      expect(SoundGroup.size, 14);
    });

    test('MemParams size and offsets', () {
      expect(MemParams.patchTempOffset, 0);
      expect(MemParams.rhythmTempOffset, 144); // 9*16
      expect(MemParams.timbreTempOffset, 484); // 144 + 85*4
      expect(MemParams.patchesOffset, 2452); // 484 + 8*246
      expect(MemParams.timbresOffset, 3476); // 2452 + 128*8
      expect(MemParams.systemOffset, 69012); // 3476 + 256*256
      expect(MemParams.size, 69035); // 69012 + 23
    });

    test('system field offsets match SYSTEM_*_OFF constants', () {
      expect(systemMasterTuneOff, 0);
      expect(systemReverbModeOff, 1);
      expect(systemReverbTimeOff, 2);
      expect(systemReverbLevelOff, 3);
      expect(systemReserveSettingsStartOff, 4);
      expect(systemReserveSettingsEndOff, 12);
      expect(systemChanAssignStartOff, 13);
      expect(systemChanAssignEndOff, 21);
      expect(systemMasterVolOff, 22);
    });
  });

  group('TimbreParam: raw bytes -> accessors (no overlap)', () {
    late Uint8List mem;
    late TimbreParam t;

    setUp(() {
      mem = Uint8List(kTimbre);
      // Distinct sentinel per byte offset.
      for (var i = 0; i < kTimbre; i++) {
        mem[i] = i & 0xff;
      }
      t = TimbreParam(mem, 0);
    });

    test('common fields at 10..13', () {
      expect(t.common.partialStructure12, mem[10]);
      expect(t.common.partialStructure34, mem[11]);
      expect(t.common.partialMute, mem[12]);
      expect(t.common.noSustain, mem[13]);
    });

    test('every partial field at its independent offset', () {
      for (var p = 0; p < 4; p++) {
        final b = partialBase(p);
        final part = t.partial(p);

        // wg at +0..7
        expect(part.wg.pitchCoarse, mem[b + 0], reason: 'p$p pitchCoarse');
        expect(part.wg.pitchFine, mem[b + 1]);
        expect(part.wg.pitchKeyfollow, mem[b + 2]);
        expect(part.wg.pitchBenderEnabled, mem[b + 3]);
        expect(part.wg.waveform, mem[b + 4]);
        expect(part.wg.pcmWave, mem[b + 5]);
        expect(part.wg.pulseWidth, mem[b + 6]);
        expect(part.wg.pulseWidthVeloSensitivity, mem[b + 7]);

        // pitchEnv at +8: depth, velo, timeKF, time[4] @11, level[5] @15
        expect(part.pitchEnv.depth, mem[b + 8]);
        expect(part.pitchEnv.veloSensitivity, mem[b + 9]);
        expect(part.pitchEnv.timeKeyfollow, mem[b + 10]);
        for (var i = 0; i < 4; i++) {
          expect(part.pitchEnv.time(i), mem[b + 11 + i]);
        }
        for (var i = 0; i < 5; i++) {
          expect(part.pitchEnv.level(i), mem[b + 15 + i]);
        }

        // pitchLFO at +20..22
        expect(part.pitchLFO.rate, mem[b + 20]);
        expect(part.pitchLFO.depth, mem[b + 21]);
        expect(part.pitchLFO.modSensitivity, mem[b + 22]);

        // tvf at +23: 9 scalars @23..31, envTime[5] @32, envLevel[4] @37
        expect(part.tvf.cutoff, mem[b + 23]);
        expect(part.tvf.resonance, mem[b + 24]);
        expect(part.tvf.keyfollow, mem[b + 25]);
        expect(part.tvf.biasPoint, mem[b + 26]);
        expect(part.tvf.biasLevel, mem[b + 27]);
        expect(part.tvf.envDepth, mem[b + 28]);
        expect(part.tvf.envVeloSensitivity, mem[b + 29]);
        expect(part.tvf.envDepthKeyfollow, mem[b + 30]);
        expect(part.tvf.envTimeKeyfollow, mem[b + 31]);
        for (var i = 0; i < 5; i++) {
          expect(part.tvf.envTime(i), mem[b + 32 + i]);
        }
        for (var i = 0; i < 4; i++) {
          expect(part.tvf.envLevel(i), mem[b + 37 + i]);
        }

        // tva at +41: 8 scalars @41..48, envTime[5] @49, envLevel[4] @54
        expect(part.tva.level, mem[b + 41]);
        expect(part.tva.veloSensitivity, mem[b + 42]);
        expect(part.tva.biasPoint1, mem[b + 43]);
        expect(part.tva.biasLevel1, mem[b + 44]);
        expect(part.tva.biasPoint2, mem[b + 45]);
        expect(part.tva.biasLevel2, mem[b + 46]);
        expect(part.tva.envTimeKeyfollow, mem[b + 47]);
        expect(part.tva.envTimeVeloSensitivity, mem[b + 48]);
        for (var i = 0; i < 5; i++) {
          expect(part.tva.envTime(i), mem[b + 49 + i]);
        }
        for (var i = 0; i < 4; i++) {
          expect(part.tva.envLevel(i), mem[b + 54 + i]);
        }
      }
    });
  });

  group('TimbreParam: accessors -> raw bytes (all fields, all partials)', () {
    test('write every field then read back and check raw slots', () {
      final mem = Uint8List(kTimbre);
      final t = TimbreParam(mem, 0);

      t.common.partialStructure12 = 3;
      t.common.partialStructure34 = 4;
      t.common.partialMute = 5;
      t.common.noSustain = 1;
      expect(mem[10], 3);
      expect(mem[11], 4);
      expect(mem[12], 5);
      expect(mem[13], 1);

      for (var p = 0; p < 4; p++) {
        final b = partialBase(p);
        final v = 10 + p; // distinct per partial
        final part = t.partial(p);

        part.wg.pitchCoarse = v;
        part.wg.pitchFine = v + 1;
        part.wg.pitchKeyfollow = v + 2;
        part.wg.pitchBenderEnabled = v + 3;
        part.wg.waveform = v + 4;
        part.wg.pcmWave = v + 5;
        part.wg.pulseWidth = v + 6;
        part.wg.pulseWidthVeloSensitivity = v + 7;
        for (var i = 0; i < 8; i++) {
          expect(mem[b + i], v + i, reason: 'p$p wg[$i]');
        }

        part.pitchEnv.depth = v;
        part.pitchEnv.veloSensitivity = v + 1;
        part.pitchEnv.timeKeyfollow = v + 2;
        for (var i = 0; i < 4; i++) {
          part.pitchEnv.setTime(i, v + 3 + i);
        }
        for (var i = 0; i < 5; i++) {
          part.pitchEnv.setLevel(i, v + 7 + i);
        }
        expect(mem[b + 8], v);
        expect(mem[b + 9], v + 1);
        expect(mem[b + 10], v + 2);
        for (var i = 0; i < 4; i++) {
          expect(mem[b + 11 + i], v + 3 + i);
        }
        for (var i = 0; i < 5; i++) {
          expect(mem[b + 15 + i], v + 7 + i);
        }

        part.pitchLFO.rate = v;
        part.pitchLFO.depth = v + 1;
        part.pitchLFO.modSensitivity = v + 2;
        expect(mem[b + 20], v);
        expect(mem[b + 21], v + 1);
        expect(mem[b + 22], v + 2);

        part.tvf.cutoff = v;
        part.tvf.resonance = v + 1;
        part.tvf.keyfollow = v + 2;
        part.tvf.biasPoint = v + 3;
        part.tvf.biasLevel = v + 4;
        part.tvf.envDepth = v + 5;
        part.tvf.envVeloSensitivity = v + 6;
        part.tvf.envDepthKeyfollow = v + 7;
        part.tvf.envTimeKeyfollow = v + 8;
        for (var i = 0; i < 5; i++) {
          part.tvf.setEnvTime(i, v + 9 + i);
        }
        for (var i = 0; i < 4; i++) {
          part.tvf.setEnvLevel(i, v + 14 + i);
        }
        for (var i = 0; i < 9; i++) {
          expect(mem[b + 23 + i], v + i, reason: 'p$p tvf scalar $i');
        }
        for (var i = 0; i < 5; i++) {
          expect(mem[b + 32 + i], v + 9 + i);
        }
        for (var i = 0; i < 4; i++) {
          expect(mem[b + 37 + i], v + 14 + i);
        }

        part.tva.level = v;
        part.tva.veloSensitivity = v + 1;
        part.tva.biasPoint1 = v + 2;
        part.tva.biasLevel1 = v + 3;
        part.tva.biasPoint2 = v + 4;
        part.tva.biasLevel2 = v + 5;
        part.tva.envTimeKeyfollow = v + 6;
        part.tva.envTimeVeloSensitivity = v + 7;
        for (var i = 0; i < 5; i++) {
          part.tva.setEnvTime(i, v + 8 + i);
        }
        for (var i = 0; i < 4; i++) {
          part.tva.setEnvLevel(i, v + 13 + i);
        }
        for (var i = 0; i < 8; i++) {
          expect(mem[b + 41 + i], v + i, reason: 'p$p tva scalar $i');
        }
        for (var i = 0; i < 5; i++) {
          expect(mem[b + 49 + i], v + 8 + i);
        }
        for (var i = 0; i < 4; i++) {
          expect(mem[b + 54 + i], v + 13 + i);
        }

        // Read back through a fresh accessor.
        final reread = t.partial(p);
        expect(reread.wg.pitchCoarse, v);
        expect(reread.tvf.envLevel(3), v + 17);
        expect(reread.tva.envLevel(3), v + 16);
      }
    });

    test('non-zero base is honoured', () {
      final mem = Uint8List(10 + kTimbre);
      final t = TimbreParam(mem, 10);
      t.partial(1).wg.waveform = 0x5a;
      expect(mem[10 + partialBase(1) + 4], 0x5a);
      expect(mem[partialBase(1) + 4], isNot(0x5a));
    });
  });

  group('TimbreParam common name', () {
    test('set pads with NUL to 10 bytes, get trims', () {
      final mem = Uint8List(kTimbre);
      final t = TimbreParam(mem, 0);
      t.common.name = 'BASS';
      expect(mem.sublist(0, 10), [66, 65, 83, 83, 0, 0, 0, 0, 0, 0]);
      expect(t.common.name, 'BASS');
    });

    test('set truncates past 10 bytes', () {
      final mem = Uint8List(kTimbre);
      final t = TimbreParam(mem, 0);
      t.common.name = 'ABCDEFGHIJKLMN';
      expect(t.common.name, 'ABCDEFGHIJ');
      expect(mem[9], 74); // 'J'
    });

    test('get trims at first NUL in raw memory', () {
      final mem = Uint8List(kTimbre);
      mem.setRange(0, 10, [65, 66, 0, 67, 68, 32, 32, 32, 32, 32]);
      final t = TimbreParam(mem, 0);
      expect(t.common.name, 'AB');
    });

    test('empty name and exactly-10 name', () {
      final mem = Uint8List(kTimbre);
      final t = TimbreParam(mem, 0);
      t.common.name = '';
      expect(t.common.name, '');
      t.common.name = '0123456789';
      expect(t.common.name, '0123456789');
    });
  });

  group('other packed structs at independent offsets', () {
    test('PatchParam', () {
      final mem = Uint8List.fromList([10, 20, 30, 40, 50, 60, 1, 99]);
      final p = PatchParam(mem, 0);
      expect(p.timbreGroup, 10);
      expect(p.timbreNum, 20);
      expect(p.keyShift, 30);
      expect(p.fineTune, 40);
      expect(p.benderRange, 50);
      expect(p.assignMode, 60);
      expect(p.reverbSwitch, 1);
      expect(p.dummy, 99);
      p.timbreGroup = 3;
      expect(mem[0], 3);
    });

    test('PatchTemp and RhythmTemp', () {
      final mem = Uint8List(20);
      final pt = PatchTemp(mem, 0);
      pt.patch.timbreNum = 42;
      pt.outputLevel = 77;
      pt.panpot = 7;
      pt.setDummyv(5, 0xab);
      expect(mem[1], 42);
      expect(mem[8], 77);
      expect(mem[9], 7);
      expect(mem[15], 0xab);
      expect(pt.patch.timbreNum, 42);

      final rt = RhythmTemp(mem, 16);
      rt.timbre = 9;
      rt.outputLevel = 8;
      rt.panpot = 7;
      rt.reverbSwitch = 1;
      expect(mem.sublist(16, 20), [9, 8, 7, 1]);
    });

    test('SystemParam fields and arrays', () {
      final mem = Uint8List(23);
      final s = SystemParam(mem, 0);
      s.masterTune = 0x4a;
      s.reverbMode = 2;
      s.reverbTime = 5;
      s.reverbLevel = 3;
      for (var i = 0; i < 9; i++) {
        s.setReserveSettings(i, 10 + i);
        s.setChanAssign(i, i + 1);
      }
      s.masterVol = 90;
      expect(mem[0], 0x4a);
      expect(mem[1], 2);
      expect(mem[2], 5);
      expect(mem[3], 3);
      for (var i = 0; i < 9; i++) {
        expect(mem[4 + i], 10 + i);
        expect(mem[13 + i], i + 1);
        expect(s.reserveSettings(i), 10 + i);
        expect(s.chanAssign(i), i + 1);
      }
      expect(mem[22], 90);
      expect(s.masterVol, 90);
    });

    test('PaddedTimbre padding at 246..255 does not touch timbre', () {
      final mem = Uint8List(256);
      final pt = PaddedTimbre(mem, 0);
      pt.setPadding(9, 0xee);
      expect(mem[255], 0xee);
      expect(mem[245], 0);
      pt.timbre.common.noSustain = 1;
      expect(mem[13], 1);
      expect(pt.timbre.common.noSustain, 1);
    });

    test('SoundGroup', () {
      final mem = Uint8List(14);
      final g = SoundGroup(mem, 0);
      g.timbreNumberTableAddrLow = 0x34;
      g.timbreNumberTableAddrHigh = 0x12;
      g.displayPosition = 5;
      g.name = 'GroupA';
      g.timbreCount = 64;
      g.pad = 0xff;
      expect(mem.sublist(0, 3), [0x34, 0x12, 5]);
      expect(g.name, 'GroupA');
      expect(g.nameByte(0), 71); // 'G'
      expect(g.nameByte(6), 0);
      expect(mem[12], 64);
      expect(mem[13], 0xff);
      expect(g.timbreCount, 64);
    });

    test('MemParams regions land at independent offsets', () {
      final mem = Uint8List(MemParams.size);
      final m = MemParams(mem, 0);

      m.patchTemp(8).outputLevel = 0x11;
      expect(mem[8 * 16 + 8], 0x11);

      m.rhythmTemp(84).timbre = 0x22;
      expect(mem[144 + 84 * 4], 0x22);

      m.timbreTemp(7).common.partialMute = 0x33;
      expect(mem[484 + 7 * 246 + 12], 0x33);

      m.patches(127).timbreGroup = 0x44;
      expect(mem[2452 + 127 * 8], 0x44);

      m.timbres(255).setPadding(0, 0x55);
      expect(mem[3476 + 255 * 256 + 246], 0x55);
      m.timbres(0).timbre.common.name = 'MEM0';
      expect(m.timbres(0).timbre.common.name, 'MEM0');

      m.system.masterVol = 0x66;
      expect(mem[69012 + 22], 0x66);
    });
  });

  group('memAddr / sysexMemAddr', () {
    // Known pairs from Structures.h (macros) and MemoryRegion.h addresses.
    test('known sysex -> compact pairs', () {
      expect(memAddr(0x000000), 0x000000);
      expect(memAddr(0x030000), 0x00c000);
      expect(memAddr(0x030110), 0x00c090);
      expect(memAddr(0x040000), 0x010000);
      expect(memAddr(0x050000), 0x014000);
      expect(memAddr(0x080000), 0x020000);
      expect(memAddr(0x100000), 0x040000);
      expect(memAddr(0x200000), 0x080000);
      expect(memAddr(0x207f7f), 0x083fff);
      expect(memAddr(0x7f0000), 0x1fc000);
    });

    test('known compact -> sysex pairs', () {
      expect(sysexMemAddr(0x000000), 0x000000);
      expect(sysexMemAddr(0x00c000), 0x030000);
      expect(sysexMemAddr(0x00c090), 0x030110);
      expect(sysexMemAddr(0x010000), 0x040000);
      expect(sysexMemAddr(0x014000), 0x050000);
      expect(sysexMemAddr(0x020000), 0x080000);
      expect(sysexMemAddr(0x040000), 0x100000);
      expect(sysexMemAddr(0x080000), 0x200000);
      expect(sysexMemAddr(0x083fff), 0x207f7f);
      expect(sysexMemAddr(0x1fc000), 0x7f0000);
    });

    test('round-trip compact -> sysex -> compact', () {
      for (var x = 0; x <= 0x1fffff; x += 997) {
        expect(memAddr(sysexMemAddr(x)), x, reason: 'x=$x');
      }
      expect(memAddr(sysexMemAddr(0x1fffff)), 0x1fffff);
    });

    test('round-trip sysex -> compact -> sysex for 7-bit-grouped addrs', () {
      for (var x = 0; x <= 0x7f7f7f; x += 7919) {
        if (x & 0x808080 != 0) continue;
        expect(sysexMemAddr(memAddr(x)), x, reason: 'x=$x');
      }
    });

    test('region starts are sysexMemAddr(memAddr(region sysex addr))', () {
      for (final sysex in [
        0x030000,
        0x030110,
        0x040000,
        0x050000,
        0x080000,
        0x100000,
        0x200000,
        0x7f0000,
      ]) {
        expect(sysexMemAddr(memAddr(sysex)), sysex);
      }
    });
  });

  group('host structs (plain classes)', () {
    test('ControlROMFeatureSet defaults false and is mutable', () {
      final f = ControlROMFeatureSet();
      expect(f.quirkKeyShift, isFalse);
      f.quirkKeyShift = true;
      f.defaultReverbMT32Compatible = true;
      expect(f.quirkKeyShift, isTrue);
      expect(f.defaultReverbMT32Compatible, isTrue);
      expect(f.oldMT32AnalogLPF, isFalse);
    });

    test('ControlROMMap round-trips fields', () {
      final map = ControlROMMap(
        shortName: 'MT32',
        pcmTable: 0x100,
        pcmCount: 64,
        timbreACompressed: true,
        timbreMaxTable: 72,
        soundGroupsTable: 14,
        soundGroupsCount: 4,
      );
      expect(map.shortName, 'MT32');
      expect(map.pcmTable, 0x100);
      expect(map.pcmCount, 64);
      expect(map.timbreACompressed, isTrue);
      expect(map.timbreMaxTable, 72);
      expect(map.soundGroupsCount, 4);
      expect(map.featureSet, isA<ControlROMFeatureSet>());
    });

    test('PCMWaveEntry and PatchCache', () {
      final pcm = ControlROMPCMStruct(pos: 1, len: 2, pitchLSB: 3, pitchMSB: 4);
      final entry = PCMWaveEntry(
        addr: 0x1234,
        len: 0x99,
        loop: true,
        controlROMPCMStruct: pcm,
      );
      expect(entry.addr, 0x1234);
      expect(entry.len, 0x99);
      expect(entry.loop, isTrue);
      expect(entry.controlROMPCMStruct!.pitchMSB, 4);

      final srcMem = Uint8List(PartialParam.size);
      final cache = PatchCache(srcPartial: PartialParam(srcMem, 0));
      cache.playPartial = true;
      cache.pcm = -1;
      cache.structurePosition = 2;
      cache.partialCount = 2;
      cache.srcPartial.wg.waveform = 1;
      expect(cache.playPartial, isTrue);
      expect(cache.pcm, -1);
      expect(cache.partialCount, 2);
      expect(srcMem[4], 1);
      expect(cache.partialParam, isNull);
    });
  });

  group('bounds checking', () {
    test('indexed accessors throw RangeError out of range', () {
      final t = TimbreParam(Uint8List(kTimbre), 0);
      expect(() => t.partial(4), throwsRangeError);
      expect(() => t.partial(-1), throwsRangeError);
      expect(() => t.partial(0).pitchEnv.time(4), throwsRangeError);
      expect(() => t.partial(0).pitchEnv.level(5), throwsRangeError);
      expect(() => t.partial(0).tvf.envTime(5), throwsRangeError);
      expect(() => t.partial(0).tva.envLevel(4), throwsRangeError);
    });

    test('constructor rejects undersized buffers', () {
      expect(() => TimbreParam(Uint8List(kTimbre - 1), 0), throwsRangeError);
      expect(() => TimbreParam(Uint8List(kTimbre), 1), throwsRangeError);
      expect(
        () => MemParams(Uint8List(MemParams.size - 1), 0),
        throwsRangeError,
      );
    });

    test('setters truncate like Bit8u assignment', () {
      final mem = Uint8List(kTimbre);
      final t = TimbreParam(mem, 0);
      t.common.partialMute = 0x1ff;
      expect(mem[12], 0xff);
      expect(t.common.partialMute, 0xff);
    });
  });
}
