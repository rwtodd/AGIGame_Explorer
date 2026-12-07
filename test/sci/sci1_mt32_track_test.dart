// SCI1 MT-32 track selection: parser, kernel, and QFG2 render proof.
//
// Synthetic fixtures only (no game bytes copied); the QFG2 group asserts
// structural facts and skips without the reference data, and the render
// group additionally skips without the Munt dylib / ROMs (same discovery
// as test/sci/sci_mt32_kernel_streaming_test.dart).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/agi_sound_player.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32emu_ffi.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_parser.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_seg_manager.dart';
import 'package:flutter_agigame/sci/engine/sci_selectors.dart';
import 'package:flutter_agigame/sci/engine/sci_sound.dart';
import 'package:flutter_agigame/sci/engine/sci_types.dart';
import 'package:flutter_agigame/sci/engine/sci_vm.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/sci/script/sci_object.dart';

import '../support/reference_games.dart';

/// Builds an SCI1 resource from [tracks] (same layout as the parser
/// tests: type byte, 6-byte descriptors, 0xFF terminators, blob bytes).
Uint8List buildSci1(List<(int, List<List<int>>)> tracks) {
  var headerSize = 1;
  for (final (_, blobs) in tracks) {
    headerSize += 1 + blobs.length * 6 + 1;
  }
  final blobOffsets = <int>[];
  var offset = headerSize;
  for (final (_, blobs) in tracks) {
    for (final b in blobs) {
      blobOffsets.add(offset);
      offset += b.length;
    }
  }
  final bb = BytesBuilder();
  var blobIndex = 0;
  for (final (type, blobs) in tracks) {
    bb.add([type]);
    for (final b in blobs) {
      final o = blobOffsets[blobIndex++];
      bb.add([0, 0, o & 0xFF, (o >> 8) & 0xFF, b.length & 0xFF, (b.length >> 8) & 0xFF]);
    }
    bb.add([0xFF]);
  }
  bb.add([0xFF]);
  for (final (_, blobs) in tracks) {
    for (final b in blobs) {
      bb.add(b);
    }
  }
  return bb.toBytes();
}

/// One descriptor blob: logical channel [ch], poly 1, then [stream].
List<int> blob(int ch, List<int> stream) => [ch, 0x01, ...stream];

/// Minimal 2-timbre patch in the M0 builder shape (mirrors the
/// streaming-test builder; synthetic, no game bytes).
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
  assert(SciMt32Patch.classify(buf) == SciMt32PatchKind.mt32);
  return buf;
}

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
    if (findMt32Roms(configuredDir: dir) != null) return dir;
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

int _peak(Int16List samples) {
  var peak = 0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

void main() {
  group('SCI1 track-type selection (synthetic)', () {
    // Type 0 (AdLib): note 60 on ch0. Type 0x0C (MT-32): note 67 on ch1
    // plus a cue 42 on ch15 — structurally distinct renditions.
    Uint8List resource() => buildSci1([
          (Sci1TrackType.adLib, [
            blob(0, [0x00, 0x90, 60, 100, 0x1E, 0x80, 60, 0, 0x00, 0xFC]),
          ]),
          (Sci1TrackType.mt32, [
            blob(1, [0x00, 0xB1, 7, 127, 0x00, 0xC1, 0, 0x1E, 0x91, 67, 90, 0x1E, 0x81, 67, 0, 0x00, 0xFC]),
            blob(15, [0x00, 0xCF, 42, 0x00, 0xFC]),
          ]),
        ]);

    test('default parses the AdLib (type-0) rendition', () {
      final track = SciMidiParser.parse(
        resource(),
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
      );
      expect(track.sci1TrackType, Sci1TrackType.adLib);
      expect(track.flagsByte, Sci1TrackType.adLib);
      final notes = track.events.where((e) => e.kind == SciMidiEventKind.noteOn);
      expect(notes, hasLength(1));
      expect(notes.single.data1, 60);
      expect(notes.single.channel, 0);
      // Late-equivalent inits carry the AdLib play bit.
      expect(track.channels[0].playMask, 0x04);
      expect(track.channels[0].rawBytes, [1, 0x04]);
      expect(track.channelMaskFor(SciMidiDevice.adLib), {0, 15});
      expect(track.cues, isEmpty);
    });

    test('sci1TrackType 0x0C parses the MT-32 rendition', () {
      final track = SciMidiParser.parse(
        resource(),
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        sci1TrackType: Sci1TrackType.mt32,
      );
      expect(track.sci1TrackType, Sci1TrackType.mt32);
      expect(track.flagsByte, Sci1TrackType.mt32);
      final notes = track.events.where((e) => e.kind == SciMidiEventKind.noteOn);
      expect(notes, hasLength(1));
      expect(notes.single.data1, 67);
      expect(notes.single.channel, 1);
      expect(track.cues.map((c) => '${c.signal}@${c.tick}'), ['42@0']);
      // Late-equivalent inits carry the MT-32 play bit so the MT-32
      // PCM source selects the rendition's channels.
      expect(track.channels[1].playMask, 0x01);
      expect(track.channels[1].rawBytes, [1, 0x01]);
      expect(track.channels[15].playMask, 0x01);
      // Channel 9 is always selected with wantsRhythm (the MT-32 PCM
      // source uses this), channel 15 always.
      expect(track.channelMaskFor(SciMidiDevice.mt32, wantsRhythm: true), {1, 9, 15});
      expect(track.totalTicks, 60);
    });

    test('missing MT-32 track throws FormatException', () {
      final data = buildSci1([
        (Sci1TrackType.adLib, [blob(0, [0x00, 0xFC])]),
      ]);
      expect(
        () => SciMidiParser.parse(
          data,
          soundFormat: SciMidiSoundFormat.sci1MultiTrack,
          sci1TrackType: Sci1TrackType.mt32,
        ),
        throwsFormatException,
      );
    });

    test('requesting the 0xF0 pseudo-track throws FormatException', () {
      expect(
        () => SciMidiParser.parse(
          resource(),
          soundFormat: SciMidiSoundFormat.sci1MultiTrack,
          sci1TrackType: Sci1TrackType.digital,
        ),
        throwsFormatException,
      );
    });

    test('digital descriptor inside the MT-32 track is captured', () {
      final data = buildSci1([
        (Sci1TrackType.mt32, [
          blob(0, [0x00, 0x90, 60, 100, 0x00, 0xFC]),
          // Digital 0xFE, rate 8000, length 1000, start 0, end 0.
          [0xFE, 0x00, 0x40, 0x1F, 0xE8, 0x03, 0, 0, 0, 0, 1, 2, 3],
        ]),
      ]);
      final track = SciMidiParser.parse(
        data,
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        sci1TrackType: Sci1TrackType.mt32,
      );
      expect(track.hasDigitalSample, isTrue);
      expect(track.sample!.sampleRate, 8000);
      expect(track.sample!.sampleLength, 1000);
      expect(track.sample!.pcmBytes, [1, 2, 3]);
      expect(track.hasAudibleNotes, isTrue);
    });

    test('sci1TrackTypes lists header track types in order', () {
      expect(SciMidiParser.sci1TrackTypes(resource()),
          [Sci1TrackType.adLib, Sci1TrackType.mt32]);
      // Malformed headers yield an empty list instead of throwing.
      expect(SciMidiParser.sci1TrackTypes(Uint8List.fromList([0x00, 1, 2])), isEmpty);
      expect(SciMidiParser.sci1TrackTypes(Uint8List(0)), isEmpty);
    });

    test('SCI0 ignores sci1TrackType and leaves sci1TrackType null', () {
      final header = Uint8List(33);
      header[0] = 0;
      final data = (BytesBuilder()
            ..add(header)
            ..add([0x00, 0x90, 60, 100, 0x00, 0xFC]))
          .toBytes();
      final track = SciMidiParser.parse(
        data,
        soundFormat: SciMidiSoundFormat.sci0,
        sci1TrackType: Sci1TrackType.mt32,
      );
      expect(track.sci1TrackType, isNull);
      expect(track.soundFormat, SciMidiSoundFormat.sci0);
    });
  });

  group('Quest for Glory 2 reference', () {
    const qfg2 = 'quest-for-glory-2';

    test('sound 700 is MT-32 only; sound 10 has both renditions', () {
      if (skipIfReferenceGameMissing(qfg2)) return;
      final vm = SciVolumeManager.fromDirectory(referenceGamePath(qfg2));
      addTearDown(vm.close);

      // The known exception: sound 700 has no type-0 AdLib track. It
      // DOES have an MT-32 track (type 0x0C).
      final s700 = vm.getResource(SciResourceType.sound, 700);
      expect(SciMidiParser.sci1TrackTypes(s700), [Sci1TrackType.mt32]);
      expect(
        () => SciMidiParser.parse(
          s700,
          soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        ),
        throwsFormatException,
        reason: 'AdLib rendition of sound 700 does not exist',
      );
      final mt32 = SciMidiParser.parse(
        s700,
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        sci1TrackType: Sci1TrackType.mt32,
      );
      expect(mt32.sci1TrackType, Sci1TrackType.mt32);
      expect(
        mt32.events.where((e) => e.kind == SciMidiEventKind.noteOn),
        isNotEmpty,
        reason: 'sound 700 MT-32 rendition has no note-ons',
      );
      expect(mt32.totalTicks, greaterThan(0));

      final s10 = vm.getResource(SciResourceType.sound, 10);
      final types = SciMidiParser.sci1TrackTypes(s10);
      expect(types, contains(Sci1TrackType.adLib));
      expect(types, contains(Sci1TrackType.mt32));
      final s10mt32 = SciMidiParser.parse(
        s10,
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        sci1TrackType: Sci1TrackType.mt32,
      );
      expect(
        s10mt32.events.where((e) => e.kind == SciMidiEventKind.noteOn),
        isNotEmpty,
        reason: 'sound 10 MT-32 rendition has no note-ons',
      );
    });

    test('sound 700 MT-32 rendition renders non-silent audio', () {
      if (skipIfReferenceGameMissing(qfg2)) return;
      if (_skipIfNoLibraryOrRoms()) return;
      final vm = SciVolumeManager.fromDirectory(referenceGamePath(qfg2));
      addTearDown(vm.close);

      final track = SciMidiParser.parse(
        vm.getResource(SciResourceType.sound, 700),
        soundFormat: SciMidiSoundFormat.sci1MultiTrack,
        sci1TrackType: Sci1TrackType.mt32,
      );
      final bindings = Mt32EmuLibrary.load(libraryPath: _locateLibrary());
      final roms = findMt32Roms(configuredDir: _locateRomDir()!);
      final synth = Mt32EmuSynth.open(
        bindings: bindings,
        controlRomPath: roms!.controlPath,
        pcmRomPath: roms.pcmPath,
      );
      addTearDown(synth.dispose);
      final driver = SciMt32Driver(patch: SciMt32Patch.parse(patch001Bytes()), sink: synth);
      driver.open();
      final source = SciMt32PcmSource(
        track,
        driver: driver,
        synth: synth,
        outputSampleRate: 44100,
      );
      final buf = Int16List(44100 * 2);
      var done = 0;
      while (source.positionFrames < 44100) {
        final step = 44100 - done;
        done += source.renderInto(buf, step);
        if (done >= 44100) break;
      }
      final peak = _peak(buf);
      // ignore: avoid_print
      print('QFG2 sound 700 (SCI1 MT-32) render peak=$peak');
      expect(peak, greaterThan(1000));
    });
  });

  group('SciKernel SCI1 MT-32 (synthetic volume)', () {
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
      kernel.call(vm, 0x31, 2, [const SciReg.fromInt(1), soundObj.pos]);
    }

    /// SCI1 volume: sound.1 is the given SCI1 resource; a view.1 record
    /// with method 2 marks the volume post-SCI01 (the kernel then parses
    /// sounds as SCI1 multi-track); patch.001 is synthetic.
    void useSci1Volume(Uint8List soundBytes) {
      try {
        if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
      } catch (_) {}
      volumeDir = Directory.systemTemp.createTempSync('sci1_mt32_kernel_');
      final soundId = (SciResourceType.sound.typeCode << 11) | 1;
      final viewId = (SciResourceType.view.typeCode << 11) | 1;
      final viewOffset = 8 + soundBytes.length;
      final mapData = Uint8List(6 * 3);
      final mbd = ByteData.sublistView(mapData);
      mbd.setUint16(0, soundId, Endian.little);
      mbd.setUint32(2, 0, Endian.little);
      mbd.setUint16(6, viewId, Endian.little);
      mbd.setUint32(8, viewOffset, Endian.little);
      mbd.setUint32(14, 0xFFFFFFFF, Endian.little); // sentinel offset
      File('${volumeDir.path}/RESOURCE.MAP').writeAsBytesSync(mapData);
      final volData = Uint8List(8 + soundBytes.length + 8 + 4);
      final vbd = ByteData.sublistView(volData);
      vbd.setUint16(0, soundId, Endian.little);
      vbd.setUint16(2, soundBytes.length + 4, Endian.little);
      vbd.setUint16(4, soundBytes.length, Endian.little);
      vbd.setUint16(6, 0, Endian.little);
      volData.setRange(8, 8 + soundBytes.length, soundBytes);
      vbd.setUint16(8 + soundBytes.length, viewId, Endian.little);
      vbd.setUint16(10 + soundBytes.length, 8, Endian.little);
      vbd.setUint16(12 + soundBytes.length, 4, Endian.little);
      vbd.setUint16(14 + soundBytes.length, 2, Endian.little);
      File('${volumeDir.path}/RESOURCE.000').writeAsBytesSync(volData);
      final patch = patch001Bytes();
      final loose = Uint8List(2 + 4 + patch.length);
      loose[0] = 0x89;
      loose[1] = 4;
      loose.setRange(6, 6 + patch.length, patch);
      File('${volumeDir.path}/patch.001').writeAsBytesSync(loose);
      kernel.volumeManager?.close();
      kernel.volumeManager = SciVolumeManager.fromDirectory(volumeDir.path);
      expect(kernel.volumeManager!.usesPostSci01Compression, isTrue);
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
    });

    tearDown(() {
      player.dispose();
      kernel.dispose();
      kernel.volumeManager?.close();
      if (volumeDir.existsSync()) volumeDir.deleteSync(recursive: true);
    });

    test('mt32 device renders an SCI1 type-0x0C-only sound', () async {
      if (_skipIfNoLibraryOrRoms()) return;
      useSci1Volume(buildSci1([
        (Sci1TrackType.mt32, [
          blob(1, [0x00, 0xB1, 7, 127, 0x00, 0xC1, 0, 30, 0x91, 60, 100, 30, 0x81, 60, 0, 10, 0xFC]),
          blob(15, [0x00, 0xCF, 42, 0x00, 0xFC]),
        ]),
      ]));
      kernel.mt32RomDirectory = _locateRomDir()!;
      kernel.sciMusicDevice = SciMusicDevice.mt32;
      play();
      await settle();

      expect(kernel.activeMt32Source, isNotNull);
      expect(kernel.mt32FallbackReason, isNull);
      expect(kernel.mt32SynthOpen, isTrue);
      final source = kernel.activeMt32Source!;
      final buf = Int16List(44100 * 2);
      var done = 0;
      while (source.positionFrames < 44100) {
        final step = 44100 - done;
        done += source.renderInto(buf, step);
        if (done >= 44100) break;
      }
      final peak = _peak(buf);
      // ignore: avoid_print
      print('kernel SCI1 MT-32 render peak=$peak');
      expect(peak, greaterThan(1000));
    });

    test('AdLib device silently skips an SCI1 MT-32-only sound', () async {
      useSci1Volume(buildSci1([
        (Sci1TrackType.mt32, [
          blob(1, [0x00, 0x91, 60, 100, 30, 0x81, 60, 0, 0x00, 0xFC]),
        ]),
      ]));
      kernel.sciMusicDevice = SciMusicDevice.adLibOpl2;
      // The sound parses null (no AdLib rendition): the kernel must not
      // crash and must not invent an AdLib source.
      play();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(kernel.activeAdLibSource, isNull);
      expect(kernel.activeMt32Source, isNull);
      // The silence must be attributable, not a bare stopped player:
      // the null-parse path records the FM fallback reason naming the
      // sound (QFG2 sound 700 is the real-world instance of this case).
      expect(kernel.adLibFallbackReason, isNotNull);
      expect(kernel.adLibFallbackReason, contains('1'));
    });
  });
}
