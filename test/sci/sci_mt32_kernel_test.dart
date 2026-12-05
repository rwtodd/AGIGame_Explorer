// Stage M1: kernel MT-32 selection is unavailable-but-honest.
//
// Under mt32 (no Munt backend until M2/M3): mixed sounds fall back to
// the legacy path with a recorded reason, sample-only sounds still play
// their sample (the every-device sample rule), and muted playback takes
// the legacy timer path. Mirrors the Stage 8 sample kernel harness.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/engine/sci_vm.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/script/sci_object.dart';

Uint8List sineRecord() {
  final b = Uint8List(28);
  b[0] = 0; b[1] = 1; b[2] = 0; b[3] = 15; b[4] = 0; b[5] = 1; b[6] = 8; b[7] = 8; b[8] = 0;
  b[13] = 0; b[14] = 1; b[16] = 15; b[18] = 1; b[19] = 8; b[20] = 8; b[21] = 0;
  return b;
}

Uint8List bank1344() {
  final data = Uint8List(kSciAdlibBank48Size);
  for (var i = 0; i < kSciAdlibInstruments48; i++) {
    data.setRange(28 * i, 28 * i + 28, sineRecord());
  }
  return data;
}

Uint8List samplePayload({required int rate, required int length}) {
  final header = Uint8List(44);
  final bd = ByteData.sublistView(header);
  bd.setUint16(14, rate, Endian.little);
  bd.setUint16(32, length, Endian.little);
  return (BytesBuilder()
        ..add(header)
        ..add(List.filled(length, 200)))
      .toBytes();
}

Uint8List lateHeader({required int flags}) {
  final header = Uint8List(33);
  header[0] = flags;
  header[1] = 1;
  header[2] = 0x14;
  header[31] = 1;
  return header;
}

Uint8List sampleOnlySound() {
  return (BytesBuilder()
        ..add(lateHeader(flags: 2))
        ..add([0x00, 0xFC])
        ..add(samplePayload(rate: 11025, length: 11025)))
      .toBytes();
}

Uint8List mixedSound() {
  return (BytesBuilder()
        ..add(lateHeader(flags: 2))
        ..add([
          0x00, 0xC0, 0,
          0x00, 0x90, 60, 100,
          0x1E, 0x80, 60, 0,
          0x00, 0xCF, 42,
          0x0A, 0xFC,
        ])
        ..add(samplePayload(rate: 11025, length: 11025)))
      .toBytes();
}

Uint8List fmSound() {
  final header = Uint8List(33);
  header[0] = 0;
  header[1] = 1;
  header[2] = 0x14;
  header[31] = 1;
  return (BytesBuilder()
        ..add(header)
        ..add([
          0x00, 0xC0, 0,
          0x00, 0x90, 60, 100,
          0x1E, 0x80, 60, 0,
          0x00, 0xCF, 42,
          0x0A, 0xFC,
        ]))
      .toBytes();
}

Directory makeVolumeDir(Uint8List soundBytes, {Uint8List? loosePatch}) {
  final dir = Directory.systemTemp.createTempSync('sci_mt32_kernel_test_');
  final mapData = Uint8List(12);
  final mbd = ByteData.sublistView(mapData);
  mbd.setUint16(0, (SciResourceType.sound.typeCode << 11) | 1, Endian.little);
  mbd.setUint32(2, 0, Endian.little);
  mbd.setUint32(8, 0xFFFFFFFF, Endian.little);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
  final volData = Uint8List(8 + soundBytes.length);
  final vbd = ByteData.sublistView(volData);
  vbd.setUint16(0, (SciResourceType.sound.typeCode << 11) | 1, Endian.little);
  vbd.setUint16(2, soundBytes.length + 4, Endian.little);
  vbd.setUint16(4, soundBytes.length, Endian.little);
  vbd.setUint16(6, 0, Endian.little);
  volData.setRange(8, 8 + soundBytes.length, soundBytes);
  File('${dir.path}/RESOURCE.000').writeAsBytesSync(volData);
  if (loosePatch != null) {
    final loose = Uint8List(2 + 4 + loosePatch.length);
    loose[0] = 0x89;
    loose[1] = 4;
    loose.setRange(6, 6 + loosePatch.length, loosePatch);
    File('${dir.path}/patch.003').writeAsBytesSync(loose);
  }
  return dir;
}

void main() {
  group('SciKernel MT-32 device (M1 plumbing)', () {
    late SciSegManager segMan;
    late SciKernel kernel;
    late SciVM vm;
    late AgiSoundPlayer player;
    late SciObject soundObj;
    late int sigSel;
    late Directory volumeDir;

    Future<void> settle() async {
      for (var i = 0; i < 100 && player.status != SoundPlayerStatus.playing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.status, SoundPlayerStatus.playing);
    }

    void play() {
      kernel.currentSciTicks = kernel.currentSciTicks;
      kernel.call(vm, 0x31, 2, [const SciReg.fromInt(1), soundObj.pos]);
    }

    void advanceTicks(int ticks) {
      for (var i = 0; i < ticks; i++) {
        kernel.advanceSciClock(hostHz: 60);
      }
    }

    void alignSlotClock() {
      kernel.currentSciTicks = kernel.currentSciTicks;
      kernel.soundSlots[soundObj.pos]!.startTick = kernel.currentSciTicks;
    }

    void useSound(Uint8List bytes, {bool withBank = true}) {
      try {
        if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
      } catch (_) {}
      volumeDir = makeVolumeDir(bytes, loosePatch: withBank ? bank1344() : null);
      kernel.volumeManager?.close();
      kernel.volumeManager = SciVolumeManager.fromDirectory(volumeDir.path);
    }

    setUp(() {
      segMan = SciSegManager();
      kernel = SciKernel();
      final selectors = SciSelectors();
      kernel.selectors = selectors;
      vm = SciVM(segManager: segMan, kernel: kernel, selectors: selectors);
      player = AgiSoundPlayer();
      kernel.soundPlayer = player;

      selectors.registerSelector('number', 100);
      selectors.registerSelector('loop', 101);
      selectors.registerSelector('priority', 102);
      selectors.registerSelector('state', 103);
      selectors.registerSelector('signal', 104);
      selectors.registerSelector('handle', 105);
      selectors.registerSelector('nodePtr', 106);
      sigSel = 104;

      final template = SciObject(
        pos: SciReg.nullReg,
        variables: [
          const SciReg.fromInt(1),
          const SciReg.fromInt(1),
          const SciReg.fromInt(0),
          const SciReg.fromInt(0),
          const SciReg.fromInt(0),
          SciReg.nullReg,
          SciReg.nullReg,
        ],
        baseVars: [100, 101, 102, 103, 104, 105, 106],
      );
      soundObj = segMan.cloneObject(template);
      useSound(fmSound());
    });

    tearDown(() {
      player.dispose();
      kernel.dispose();
      kernel.volumeManager?.close();
      if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
    });

    test('mt32 + mixed sound => legacy path with fallback reason recorded',
        () async {
      useSound(mixedSound());
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();
      alignSlotClock();

      expect(kernel.activeAdLibSource, isNull);
      expect(kernel.activeSampleSource, isNull);
      expect(player.isGenericActive, isFalse);
      expect(kernel.mt32FallbackReason, isNotNull);
      expect(kernel.mt32FallbackReason, contains('MT-32'));

      // Legacy cues still work (cue 42 at tick 30).
      advanceTicks(30);
      kernel.updateSci0Cues(vm);
      expect(soundObj.getProp(segMan, sigSel).toUint16(), 42);
    });

    test('mt32 + sample-only sound => sample source still starts', () async {
      useSound(sampleOnlySound());
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();

      expect(kernel.activeSampleSource, isNotNull);
      expect(kernel.activeAdLibSource, isNull);
      expect(player.isGenericActive, isTrue);
      expect(kernel.mt32FallbackReason, isNull);
    });

    test('mt32 muted => legacy timer path (no fallback reason, no sources)',
        () async {
      useSound(mixedSound());
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      // Mute first (subop 4, arg 0 = muted), then play.
      kernel.call(vm, 0x31, 2, [const SciReg.fromInt(4), const SciReg.fromInt(0)]);
      play();
      await settle();

      expect(kernel.activeAdLibSource, isNull);
      expect(kernel.activeSampleSource, isNull);
      expect(kernel.mt32FallbackReason, isNull);
    });

    test('mt32 polyphony reports like legacy (3 in tandy mode)', () {
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      final poly = kernel.call(vm, 0x31, 2, [const SciReg.fromInt(11), const SciReg.fromInt(0)]);
      expect(poly.toUint16(), 3);
    });

    test('legacy/adLib/soundBlaster leave mt32FallbackReason null', () async {
      kernel.sciMusicDevice = SciMusicDevice.legacyPsg;
      play();
      await settle();
      expect(kernel.mt32FallbackReason, isNull);
      kernel.sciMusicDevice = SciMusicDevice.soundBlaster;
      expect(kernel.mt32FallbackReason, isNull);
    });
  });
}
