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
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

Uint8List sequentialVocab(List<String> names) {
  final out = BytesBuilder();
  for (final n in names) {
    out.add(ascii.encode(n));
    out.addByte(0);
  }
  return out.takeBytes();
}

Uint8List offsetTableVocab(List<String> names) {
  final out = BytesBuilder();
  final count = names.length;
  final offsets = <int>[];
  var cursor = 2 + count * 2;
  for (final n in names) {
    offsets.add(cursor);
    cursor += 2 + n.length;
  }
  final header = ByteData(count * 2 + 2);
  header.setUint16(0, count, Endian.little);
  for (var i = 0; i < count; i++) {
    header.setUint16(2 + i * 2, offsets[i], Endian.little);
  }
  out.add(header.buffer.asUint8List());
  for (final n in names) {
    final b = ByteData(2);
    b.setUint16(0, n.length, Endian.little);
    out.add(b.buffer.asUint8List());
    out.add(ascii.encode(n));
  }
  return out.takeBytes();
}

void main() {
  group('VOCAB.999 kernel numbering', () {
    test('parses sequential null-terminated vocab', () {
      final names = SciKernel.parseKernelVocabNames(sequentialVocab(['Load', 'UnLoad', 'Random']));
      expect(names, ['Load', 'UnLoad', 'Random']);
    });

    test('parses offset-table vocab (997-style)', () {
      final names = SciKernel.parseKernelVocabNames(offsetTableVocab(['Load', 'UnLoad', 'Random']));
      expect(names, ['Load', 'UnLoad', 'Random']);
    });

    test('non-vocab bytes yield no names', () {
      expect(SciKernel.parseKernelVocabNames(Uint8List(0)), isEmpty);
      expect(SciKernel.parseKernelVocabNames(Uint8List.fromList([1, 2, 3])), isEmpty);
    });

    test('QFG2 (no FOpen family) numbers SinMult at 0x68, CanBeHere at 0x4D', () {
      final dir = Directory('reference_games/quest-for-glory-2');
      if (!dir.existsSync()) {
        markTestSkipped('QFG2 reference tree missing');
        return;
      }
      final vol = SciVolumeManager.fromDirectory(dir.path);
      final names = SciKernel.parseKernelVocabNames(vol.getResource(SciResourceType.vocab, 999));
      expect(names[0], 'Load');
      expect(names.indexOf('FOpen'), -1);
      expect(names.indexOf('Random'), 60);
      expect(names.indexOf('CanBeHere'), 0x4D);
      expect(names.indexOf('SinMult'), 0x68);
      expect(names.indexOf('CosMult'), 0x69);
      expect(names.indexOf('GetSaveDir'), 0x64);
    });

    test('PQ2 (with FOpen family) matches the built-in fixed table', () {
      final dir = Directory('reference_games/police-quest-2');
      if (!dir.existsSync()) {
        markTestSkipped('PQ2 reference tree missing');
        return;
      }
      final vol = SciVolumeManager.fromDirectory(dir.path);
      final names = SciKernel.parseKernelVocabNames(vol.getResource(SciResourceType.vocab, 999));
      expect(names.indexOf('FOpen'), 41);
      expect(names.indexOf('Random'), 0x40);
      expect(names.indexOf('CanBeHere'), 0x51);
      expect(names.indexOf('GetSaveDir'), 0x68);
    });

    test('dispatch follows the per-game table: 0x68 is SinMult, not GetSaveDir', () {
      final kernel = SciKernel();
      final vm = SciVM(segManager: SciSegManager(), kernel: kernel, selectors: SciSelectors());
      // QFG2 numbering: 0x68 SinMult, 0x69 CosMult, 0x4D CanBeHere, 0x64 GetSaveDir.
      kernel.loadKernelVocabNames(sequentialVocab([
        'Load', 'UnLoad', 'ScriptID', 'DisposeScript', 'Clone', 'DisposeClone',
        'IsObject', 'RespondsTo', 'DrawPic', 'Show', 'PicNotValid', 'Animate',
        'SetNowSeen', 'NumLoops', 'NumCels', 'CelWide', 'CelHigh', 'DrawCel',
        'AddToPic', 'NewWindow', 'GetPort', 'SetPort', 'DisposeWindow',
        'DrawControl', 'HiliteControl', 'EditControl', 'TextSize', 'Display',
        'GetEvent', 'GlobalToLocal', 'LocalToGlobal', 'MapKeyToDir', 'DrawMenuBar',
        'MenuSelect', 'AddMenu', 'DrawStatus', 'Parse', 'Said', 'SetSynonyms',
        'HaveMouse', 'SetCursor', 'SaveGame', 'RestoreGame', 'RestartGame',
        'GameIsRestarting', 'DoSound', 'NewList', 'DisposeList', 'NewNode',
        'FirstNode', 'LastNode', 'EmptyList', 'NextNode', 'PrevNode', 'NodeValue',
        'AddAfter', 'AddToFront', 'AddToEnd', 'FindKey', 'DeleteKey', 'Random',
        'Abs', 'Sqrt', 'GetAngle', 'GetDistance', 'Wait', 'GetTime', 'StrEnd',
        'StrCat', 'StrCmp', 'StrLen', 'StrCpy', 'Format', 'GetFarText',
        'ReadNumber', 'BaseSetter', 'DirLoop', 'CanBeHere', 'OnControl',
        'InitBresen', 'DoBresen', 'DoAvoider', 'SetJump', 'SetDebug', 'InspectObj',
        'ShowSends', 'ShowObjs', 'ShowFree', 'MemoryInfo', 'StackUsage',
        'Profiler', 'GetMenu', 'SetMenu', 'GetSaveFiles', 'GetCWD', 'CheckFreeSpace',
        'ValidPath', 'CoordPri', 'StrAt', 'DeviceInfo', 'GetSaveDir',
        'CheckSaveGame', 'ShakeScreen', 'FlushResources', 'SinMult', 'CosMult',
      ]));
      expect(kernel.getKernelName(0x68), 'SinMult');
      expect(kernel.getKernelName(0x69), 'CosMult');
      expect(kernel.getKernelName(0x4D), 'CanBeHere');
      expect(kernel.resolveEntry(0x68)?.name, 'SinMult');
      // sin(90 degrees) * 100 = 100: must not be the GetSaveDir pointer.
      final s = kernel.call(vm, 0x68, 2, [const SciReg.fromInt(90), const SciReg.fromInt(100)]);
      expect(s.toUint16(), 100);
      final c = kernel.call(vm, 0x69, 2, [const SciReg.fromInt(0), const SciReg.fromInt(100)]);
      expect(c.toUint16(), 100);
    });

    test('unknown vocab names resolve to no entry (never misdispatch)', () {
      final kernel = SciKernel();
      kernel.loadKernelVocabNames(sequentialVocab(['Load', 'UnLoad', 'NoSuchKernel']));
      // With a vocab loaded, an unimplemented name is a stub (null),
      // NOT the unrelated fixed-table entry at that number (ScriptID).
      expect(kernel.resolveEntry(2), isNull);
      expect(kernel.isStubKernel(2), isTrue);
      // Beyond the vocab, the numeric table still applies.
      expect(kernel.resolveEntry(0x40)?.name, isNotNull);
    });

    test('trig name variants resolve to their own operations', () {
      final kernel = SciKernel();
      final vm = SciVM(segManager: SciSegManager(), kernel: kernel, selectors: SciSelectors());
      final names = List<String>.generate(0x70, (i) => 'K$i');
      names[0] = 'Load';
      names[0x6C] = 'TimesSin';
      names[0x6D] = 'TimesCos';
      names[0x6E] = 'TimesTan';
      names[0x6F] = 'TimesCot';
      kernel.loadKernelVocabNames(sequentialVocab(names));
      expect(kernel.resolveEntry(0x6C)?.name, 'TimesSin');
      expect(kernel.resolveEntry(0x6E)?.name, 'TimesTan');
      // TimesSin == SinMult: sin(90) * 100 = 100.
      expect(
        kernel.call(vm, 0x6C, 2, [const SciReg.fromInt(90), const SciReg.fromInt(100)]).toSint16(),
        100,
      );
      // TimesTan: -(tan(45°) * 1000) ≈ -1000 (not SinDiv's 1000/sin).
      expect(
        kernel.call(vm, 0x6E, 2, [const SciReg.fromInt(135), const SciReg.fromInt(1000)]).toSint16(),
        inInclusiveRange(-1000, -999),
      );
      // TimesCot: tan(45°) * 1000 ≈ 1000.
      expect(
        kernel.call(vm, 0x6F, 2, [const SciReg.fromInt(45), const SciReg.fromInt(1000)]).toSint16(),
        inInclusiveRange(999, 1000),
      );
    });
  });

  group('QFG2 / KQ1-SCI boot past Actor.findPosn', () {
    for (final game in ['quest-for-glory-2', 'kings-quest-1-sci']) {
      test('$game exits speedChecker.init: top frame is no longer findPosn', () {
        final dir = Directory('reference_games/$game');
        if (!dir.existsSync()) {
          markTestSkipped('$game reference tree missing');
          return;
        }
        final engine = SciGameEngine(volumeManager: SciVolumeManager.fromDirectory(dir.path));
        engine.initializeGame();
        engine.start();
        final startSteps = engine.vm.stepCounter;
        for (var t = 0; t < 120; t++) {
          engine.tick();
          final stack = engine.vm.executionStack;
          if (stack.isEmpty) break;
          final topSel = engine.selectors.getSelectorName(stack.last.selector);
          if (topSel != 'findPosn') break;
        }
        final stack = engine.vm.executionStack;
        if (stack.isNotEmpty) {
          expect(engine.selectors.getSelectorName(stack.last.selector), isNot('findPosn'));
        }
        // Bounded: never burns tens of millions of steps in the loop.
        expect(engine.vm.stepCounter - startSteps, lessThan(2000000));
        engine.dispose();
      }, timeout: const Timeout(Duration(minutes: 3)));
    }
  });
}
