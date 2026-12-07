// SCI01 FileIO / GetCWD / ATan kernel tests.
//
// QFG2 and KQ1-SCI call the consolidated FileIO kernel (SCI01 0x74) and
// GetCWD at boot; the stub answers broke character save/load and the
// directory poll. FileIO subops follow kfile.cpp kFileIO_* return
// conventions for SCI<2 (SIGNAL_REG failure, byte counts, bool seek).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/engine/sci_vm.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

Uint8List sequentialVocab(List<String> names) {
  final out = BytesBuilder();
  for (final n in names) {
    out.add(ascii.encode(n));
    out.addByte(0);
  }
  return out.takeBytes();
}

/// Minimal RESOURCE.MAP (one Text-0 entry + sentinel) so fromDirectory
/// accepts a temp game directory without real resources.
void writeMinimalMap(Directory dir) {
  final mapData = Uint8List(12);
  final bd = ByteData.sublistView(mapData);
  bd.setUint16(0, 0x1800, Endian.little);
  bd.setUint32(2, 1 << 26, Endian.little);
  bd.setUint32(8, 0xFFFFFFFF, Endian.little);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
}

void main() {
  late Directory tempDir;
  late SciVolumeManager vol;
  late SciKernel kernel;
  late SciVM vm;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sci_fileio_test_');
    writeMinimalMap(tempDir);
    vol = SciVolumeManager.fromDirectory(tempDir.path);
    kernel = SciKernel();
    vm = SciVM(
      segManager: SciSegManager(),
      kernel: kernel,
      selectors: SciSelectors(),
      volumeManager: vol,
    );
  });

  tearDown(() {
    vol.close();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  SciReg fileio(int subop, List<SciReg> args) =>
      kernel.call(vm, 0x74, 1 + args.length, [SciReg.fromInt(subop), ...args]);

  void loadQfg2ishVocab() {
    final names = List<String>.generate(0x7B, (i) => 'K$i');
    names[0] = 'Load';
    names[0x74] = 'FileIO';
    names[0x79] = 'ATan';
    kernel.loadKernelVocabNames(sequentialVocab(names));
  }

  group('GetCWD (0x62)', () {
    test('returns a stable non-empty pointer equal to the game dir', () {
      final first = kernel.call(vm, 0x62, 0, []);
      expect(first.isPointer, isTrue);
      expect(vm.segManager.getString(first), tempDir.path);
      final second = kernel.call(vm, 0x62, 0, []);
      expect(second.segment, first.segment);
      expect(second.offset, first.offset);
      expect(kernel.stubHitCounts.containsKey(0x62), isFalse);
    });

    test('returns "." when no volume is attached', () {
      final lone = SciKernel();
      final loneVm = SciVM(segManager: SciSegManager(), kernel: lone, selectors: SciSelectors());
      final ptr = lone.call(loneVm, 0x62, 0, []);
      expect(loneVm.segManager.getString(ptr), '.');
    });
  });

  group('ATan (name-only, SCI01 0x79)', () {
    setUp(loadQfg2ishVocab);

    SciReg atan(int y, int x) =>
        kernel.call(vm, 0x79, 2, [SciReg.fromInt(y), SciReg.fromInt(x)]);

    test('known values: atan(y/x) in degrees, truncated toward zero', () {
      expect(atan(1, 1).toSint16(), 45);
      expect(atan(3, 4).toSint16(), 36);
      expect(atan(0, 5).toSint16(), 0);
      expect(atan(-1, 1).toSint16(), -45);
      expect(atan(1, -1).toSint16(), -45);
      expect(atan(-5, -2).toSint16(), 68);
    });

    test('x == 0 yields +/-90 by sign of y', () {
      expect(atan(7, 0).toSint16(), 90);
      expect(atan(-7, 0).toSint16(), -90);
      expect(atan(0, 0).toSint16(), 0);
    });
  });

  group('FileIO (name-only, SCI01 0x74)', () {
    setUp(loadQfg2ishVocab);

    test('round trip: create, write string, reopen, read string, seek+raw, find, unlink', () {
      final name = vm.segManager.allocString('TEST.TXT');
      final handle = fileio(0, [name, const SciReg.fromInt(2)]).toUint16();
      expect(handle, isNot(0));
      expect(handle, isNot(0xFFFF));

      final written = fileio(6, [SciReg.fromInt(handle), vm.segManager.allocString('hello')]);
      expect(written.toUint16(), 5);
      fileio(1, [SciReg.fromInt(handle)]);

      final reopen = fileio(0, [name, const SciReg.fromInt(1)]).toUint16();
      expect(reopen, isNot(0xFFFF));

      final dest = vm.segManager.allocString('B' * 256);
      final read = fileio(5, [dest, const SciReg.fromInt(64), SciReg.fromInt(reopen)]);
      expect(read.segment, dest.segment);
      expect(read.offset, dest.offset);
      expect(vm.segManager.getString(read), 'hello');

      // Seek back to start and read raw slice.
      expect(fileio(7, [SciReg.fromInt(reopen), const SciReg.fromInt(0), const SciReg.fromInt(0)]).toUint16(), 1);
      final rawBuf = vm.segManager.allocString('B' * 256);
      final raw = fileio(2, [SciReg.fromInt(reopen), rawBuf, const SciReg.fromInt(2)]);
      expect(raw.toUint16(), 2);
      expect(vm.segManager.readByte(rawBuf, 0), 'h'.codeUnitAt(0));
      expect(vm.segManager.readByte(rawBuf, 1), 'e'.codeUnitAt(0));

      // DOS wildcard finds the created file.
      final findBuf = vm.segManager.allocString('B' * 256);
      final found = fileio(8, [vm.segManager.allocString('TEST.*'), findBuf, const SciReg.fromInt(0)]);
      expect(found.toUint16(), 1);
      expect(vm.segManager.getString(findBuf), 'TEST.TXT');

      fileio(1, [SciReg.fromInt(reopen)]);
      expect(fileio(4, [name]).toUint16(), 1);
      expect(File('${tempDir.path}/TEST.TXT').existsSync(), isFalse);
    });

    test('OpenOrFail on a missing file returns SIGNAL, no throw', () {
      final name = vm.segManager.allocString('NOPE.TXT');
      final result = fileio(0, [name, const SciReg.fromInt(1)]);
      expect(result.segment, 0);
      expect(result.offset, 0xFFFF);
    });

    test('traversal / separator / absolute names are rejected', () {
      for (final bad in ['../evil', 'a/b', r'C:\evil', '']) {
        final result = fileio(0, [vm.segManager.allocString(bad), const SciReg.fromInt(2)]);
        expect(result.offset, 0xFFFF, reason: 'name "$bad" must fail with SIGNAL');
      }
      // Nothing written outside (or inside, under the traversal name).
      expect(File('${tempDir.parent.path}/evil').existsSync(), isFalse);
      expect(File('${tempDir.path}/evil').existsSync(), isFalse);
    });

    test('closed-handle reuse fails gracefully', () {
      final name = vm.segManager.allocString('GONE.TXT');
      final handle = fileio(0, [name, const SciReg.fromInt(2)]).toUint16();
      fileio(6, [SciReg.fromInt(handle), vm.segManager.allocString('x')]);
      fileio(1, [SciReg.fromInt(handle)]);
      final buf = vm.segManager.allocString('B' * 64);
      expect(fileio(2, [SciReg.fromInt(handle), buf, const SciReg.fromInt(1)]).toUint16(), 0);
      expect(fileio(6, [SciReg.fromInt(handle), vm.segManager.allocString('y')]).offset, 0);
    });

    test('write-raw then read-raw round trip with seek', () {
      final name = vm.segManager.allocString('RAW.BIN');
      final handle = fileio(0, [name, const SciReg.fromInt(0)]).toUint16();
      final src = vm.segManager.allocString('\x01\x02\x03\x04');
      // allocString is NUL-safe text; write 4 raw bytes via its codes.
      final wrote = fileio(3, [SciReg.fromInt(handle), src, const SciReg.fromInt(4)]);
      expect(wrote.toUint16(), 4);
      fileio(7, [SciReg.fromInt(handle), const SciReg.fromInt(1), const SciReg.fromInt(0)]);
      final dst = vm.segManager.allocString('B' * 64);
      final read = fileio(2, [SciReg.fromInt(handle), dst, const SciReg.fromInt(3)]);
      expect(read.toUint16(), 3);
      expect(vm.segManager.readByte(dst, 0), 2);
      expect(vm.segManager.readByte(dst, 1), 3);
      fileio(1, [SciReg.fromInt(handle)]);
    });

    test('unknown / SCI1.1 subops return SIGNAL', () {
      expect(fileio(99, []).offset, 0xFFFF);
      expect(fileio(11, []).offset, 0xFFFF);
    });
  });

  group('name resolution', () {
    test('QFG2-shaped vocab dispatches FileIO/ATan by name, not numeric slot', () {
      loadQfg2ishVocab();
      expect(kernel.getKernelName(0x74), 'FileIO');
      expect(kernel.resolveEntry(0x79)?.name, 'ATan');
      expect(kernel.isStubKernel(0x74), isFalse);
      expect(kernel.isStubKernel(0x79), isFalse);
      // ATan via vocab index: atan(1,1) == 45 proves real dispatch.
      expect(
        kernel.call(vm, 0x79, 2, [const SciReg.fromInt(1), const SciReg.fromInt(1)]).toSint16(),
        45,
      );
      expect(kernel.stubHitCounts.containsKey(0x79), isFalse);
    });
  });

  group('corpus boot smoke (skip-gated)', () {
    test('QFG2 400 ticks no longer reports FileIO/GetCWD stub hits',
        () {
      final dir = Directory('reference_games/quest-for-glory-2');
      if (!dir.existsSync()) {
        markTestSkipped('QFG2 reference tree missing');
        return;
      }
      final vol2 = SciVolumeManager.fromDirectory(dir.path);
      addTearDown(vol2.close);
      final engine = SciGameEngine(volumeManager: vol2);
      addTearDown(engine.dispose);
      engine.initializeGame();
      engine.start();
      for (var i = 0; i < 400; i++) {
        engine.tick();
      }
      final stubNames = engine.kernel.stubHitCounts.keys
          .map(engine.kernel.getKernelName)
          .toSet();
      expect(stubNames.contains('FileIO'), isFalse,
          reason: 'FileIO must not be a stub hit: $stubNames');
      expect(stubNames.contains('GetCWD'), isFalse,
          reason: 'GetCWD must not be a stub hit: $stubNames');
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
