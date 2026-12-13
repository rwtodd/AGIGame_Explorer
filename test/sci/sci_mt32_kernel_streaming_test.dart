// Stage M3: kernel MT-32 streaming through a real Munt session.
//
// The happy path (active MT-32 source + non-silent frames) SKIPS
// when the dylib or ROMs are absent (same discovery as
// test/audio/sci_mt32_ffi_test.dart); the SCI1 and no-ROMs fallback
// tests need no backend and always run. The volume carries a
// synthetic 2-timbre patch.001 as a loose file (synthesized in
// this file, mirroring the M0/M1 driver-test builder — no game
// bytes) and a synthetic sound with an MT-32 channel-1 note.
//
// NOTE on the no-ROMs test: findMt32Roms also scans
// MT32EMU_ROM_DIR when exported. That var is unset in CI; a dev
// with it exported could make this test flake (the scan would find
// real ROMs and the expectation would flip). The test uses
// mt32RomDirectory='' and a game dir without ROMs, the product
// order; the env candidate is the accepted residual risk.

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/engine/sci_vm.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/script/sci_object.dart';

String? _locateLibrary() {
  final env = Platform.environment['MT32EMU_LIBRARY'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final candidate = 'build/mt32emu/libmt32emu.dylib';
  if (File(candidate).existsSync()) return candidate;
  return null;
}

String? _locateRomDir() {
  for (final dir in <String>[
    if ((Platform.environment['MT32EMU_ROM_DIR'] ?? '').isNotEmpty)
      Platform.environment['MT32EMU_ROM_DIR']!,
    '/Users/rtodd/gog/extras',
  ]) {
    final roms = findMt32Roms(configuredDir: dir);
    if (roms != null) return dir;
  }
  return null;
}

bool _skipIfNoLibraryOrRoms() {
  if (_locateLibrary() == null) {
    markTestSkipped('mt32emu dylib not found (run tool/build_mt32emu.sh)');
    return true;
  }
  if (_locateRomDir() == null) {
    markTestSkipped('MT-32 ROMs not found (MT32EMU_ROM_DIR or /Users/rtodd/gog/extras)');
    return true;
  }
  return false;
}

/// Minimal 2-timbre patch in the M0 builder shape (492 + 2*246
/// bytes; volume 42, reverb index 3).
Uint8List patch001Bytes() {
  const timbres = 2;
  final size = kSciMt32HeaderSize + kSciMt32TimbreRecordSize * timbres;
  final buf = Uint8List(size);
  buf[60] = 42;
  buf[61] = 0;
  buf[62] = 3;
  for (var j = 0; j < 3; j++) {
    for (var i = 0; i < 11; i++) {
      buf[74 + j * 11 + i] = (i * 20 + j) & 0xFF;
    }
  }
  for (var k = 0; k < 256; k++) {
    buf[107 + k] = k & 0xFF;
  }
  for (var k = 0; k < 128; k++) {
    buf[107 + 256 + k] = (0x80 + k) & 0xFF;
  }
  buf[491] = timbres;
  for (var t = 0; t < timbres; t++) {
    for (var k = 0; k < kSciMt32TimbreRecordSize; k++) {
      buf[492 + 246 * t + k] = (t * 7 + k) & 0xFF;
    }
  }
  // Sanity: this must classify as MT-32 in the kernel.
  assert(SciMt32Patch.classify(buf) == SciMt32PatchKind.mt32);
  return buf;
}

/// Sound with an MT-32 channel-1 note (late header: ch1 mask 0x01):
/// CC7 127, program 0, note on at tick 30, off at tick 60, cue 42
/// at tick 30 via channel 15.
Uint8List mt32Sound() {
  final header = Uint8List(33);
  header[0] = 0;
  header[3] = 0;
  header[4] = 0x01; // channel 1 play mask (MT-32 bit).
  return (BytesBuilder()
        ..add(header)
        ..add([
          0x00, 0xB1, 7, 127, // CC7
          0x00, 0xC1, 0, // program 0
          30, 0x91, 60, 100, // note on @tick 30
          0x00, 0xCF, 42, // cue 42 @tick 30 (ch 15)
          30, 0x81, 60, 0, // note off @tick 60
          0x0A, 0xFC, // end of track
        ]))
      .toBytes();
}

Directory makeVolumeDir(Uint8List soundBytes, {Uint8List? loosePatch001}) {
  final dir = Directory.systemTemp.createTempSync('sci_mt32_stream_test_');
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
  if (loosePatch001 != null) {
    final loose = Uint8List(2 + 4 + loosePatch001.length);
    loose[0] = 0x89;
    loose[1] = 4;
    loose.setRange(6, 6 + loosePatch001.length, loosePatch001);
    File('${dir.path}/patch.001').writeAsBytesSync(loose);
  }
  return dir;
}

SciMidiTrack sci1Track() {
  final fixed = <SciMidiChannelInit>[
    for (var i = 0; i < 16; i++)
      SciMidiChannelInit(
        channel: i,
        rawBytes: const [0, 0],
        requestedVoices: 0,
        playMask: 0,
      ),
  ];
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    soundFormat: SciMidiSoundFormat.sci1MultiTrack,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: fixed,
    events: const [],
    cues: const [],
    loopTick: null,
    totalTicks: 60,
    hasEndOfTrack: false,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

int _peak(Int16List samples) {
  var peak = 0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

double _rms(Int16List samples) {
  if (samples.isEmpty) return 0;
  var sum = 0.0;
  for (final s in samples) {
    sum += s * s;
  }
  return sqrt(sum / samples.length);
}

/// Renders [frames] frames from an MT-32 PCM source.
Int16List _renderSource(SciMt32PcmSource source, int frames) {
  final buf = Int16List(frames * 2);
  var done = 0;
  while (done < frames) {
    done += source.renderInto(buf, frames - done);
    if (done >= frames) break;
  }
  return buf;
}

void main() {
  group('SciKernel MT-32 streaming (M3)', () {
    late SciSegManager segMan;
    late SciKernel kernel;
    late SciVM vm;
    late AgiSoundPlayer player;
    late SciObject soundObj;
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

    void useVolume(Uint8List soundBytes, {Uint8List? patch001}) {
      try {
        if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
      } catch (_) {}
      volumeDir = makeVolumeDir(soundBytes, loosePatch001: patch001);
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
      useVolume(mt32Sound(), patch001: patch001Bytes());
    });

    tearDown(() {
      player.dispose();
      kernel.dispose();
      kernel.volumeManager?.close();
      if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
    });

    test('mt32 + patch.001 + ROMs => MT-32 source, non-silent frames', () async {
      if (_skipIfNoLibraryOrRoms()) return;
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();

      expect(kernel.activeMt32Source, isNotNull);
      expect(kernel.activeAdLibSource, isNull);
      expect(kernel.activeSampleSource, isNull);
      expect(player.isGenericActive, isTrue);
      expect(kernel.mt32FallbackReason, isNull);
      expect(kernel.mt32SynthOpen, isTrue);
      expect(kernel.mt32LoadedPatch, isNotNull);

      final source = kernel.activeMt32Source!;
      final buf = Int16List(44100 * 2);
      var done = 0;
      while (source.positionFrames < 44100) {
        final step = 44100 - done;
        done += source.renderInto(buf, step);
        if (done >= 44100) break;
      }
      final peak = _peak(buf);
      final rms = _rms(buf);
      // ignore: avoid_print
      print('kernel MT-32 render peak=$peak rms=${rms.toStringAsFixed(1)}');
      expect(peak, greaterThan(1000));
      expect(rms, greaterThan(10));
    });

    test('two sequential sound starts reuse the same synth session',
        () async {
      if (_skipIfNoLibraryOrRoms()) return;
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();
      expect(kernel.mt32SynthOpen, isTrue);
      expect(kernel.mt32FallbackReason, isNull);
      final firstSource = kernel.activeMt32Source!;
      final firstDriver = kernel.mt32Driver;
      expect(firstDriver, isNotNull);
      final firstPeak = _peak(
          _renderSource(firstSource, 44100));
      expect(firstPeak, greaterThan(1000));

      // Stop (the crash path) then start again: same session drives
      // the second source — no fallback, no re-dump, non-silent.
      kernel.call(vm, 0x31, 2, [const SciReg.fromInt(5), soundObj.pos]);
      play();
      await settle();
      expect(kernel.activeMt32Source, isNotNull);
      expect(kernel.mt32SynthOpen, isTrue);
      expect(kernel.mt32FallbackReason, isNull);
      expect(identical(kernel.mt32Driver, firstDriver), isTrue);
      final secondPeak = _peak(
          _renderSource(kernel.activeMt32Source!, 44100));
      expect(secondPeak, greaterThan(1000));
    });

    // Phase 5: backend selection. Dart is the default and needs no
    // dylib; FFI stays selectable for the soak.
    test('default backend is dart and opens a DartMt32Session', () async {
      if (_locateRomDir() == null) {
        markTestSkipped('MT-32 ROMs not found');
        return;
      }
      expect(kernel.mt32Backend, SciMt32Backend.dart);
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();
      expect(kernel.activeMt32Source, isNotNull);
      expect(kernel.activeMt32Source!.debugSynth, isA<DartMt32Session>());
      expect(kernel.mt32FallbackReason, isNull);
      final peak = _peak(_renderSource(kernel.activeMt32Source!, 44100));
      expect(peak, greaterThan(1000));
    });

    test('ffi backend opens an Mt32EmuSynth session', () async {
      if (_skipIfNoLibraryOrRoms()) return;
      kernel.mt32Backend = SciMt32Backend.ffi;
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();
      expect(kernel.activeMt32Source, isNotNull);
      expect(kernel.activeMt32Source!.debugSynth, isA<Mt32EmuSynth>());
      final peak = _peak(_renderSource(kernel.activeMt32Source!, 44100));
      expect(peak, greaterThan(1000));
    });

    test('switching backend disposes the live session', () async {
      if (_locateRomDir() == null) {
        markTestSkipped('MT-32 ROMs not found');
        return;
      }
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();
      expect(kernel.mt32SynthOpen, isTrue);
      final dartSynth = kernel.activeMt32Source!.debugSynth;
      kernel.mt32Backend = SciMt32Backend.ffi;
      expect(kernel.mt32SynthOpen, isFalse);
      expect(
        () => dartSynth.renderInt16(Int16List(2), 1),
        throwsStateError,
      );
      // Same-value assignment is a no-op (no dispose churn).
      kernel.mt32Backend = SciMt32Backend.ffi;
      expect(kernel.mt32Backend, SciMt32Backend.ffi);
    });

    test('SciMt32Backend.fromName parsing', () {
      expect(SciMt32Backend.fromName('ffi'), SciMt32Backend.ffi);
      expect(SciMt32Backend.fromName('dart'), SciMt32Backend.dart);
      expect(SciMt32Backend.fromName(null), SciMt32Backend.dart);
      expect(SciMt32Backend.fromName('bogus'), SciMt32Backend.dart);
    });

    test('SCI1 track under mt32 => legacy with SCI1 reason', () async {
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      // Replace the slot's parsed track with an SCI1 one after the
      // slot has been created by init (resourceId already matches
      // sound 1, so _soundPlay will not reload).
      play();
      await settle();
      final slot = kernel.soundSlots[soundObj.pos]!;
      final original = slot.parsedSound!;
      slot.parsedSound = SciParsedSound(
        sound: original.sound,
        cues: original.cues,
        loopTick: original.loopTick,
        totalTicks: original.totalTicks,
        track: sci1Track(),
      );
      kernel.call(vm, 0x31, 2, [const SciReg.fromInt(5), soundObj.pos]);
      play();
      await settle();

      expect(kernel.activeMt32Source, isNull);
      expect(player.isGenericActive, isFalse);
      expect(kernel.mt32FallbackReason, contains('SCI1'));
    });

    test('mt32 with no ROM dir => legacy + ROM reason', () async {
      kernel.mt32RomDirectory = '';
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();

      expect(kernel.activeMt32Source, isNull);
      expect(kernel.activeAdLibSource, isNull);
      expect(player.isGenericActive, isFalse);
      expect(kernel.mt32FallbackReason, contains('ROM'));
    });
  });
}
