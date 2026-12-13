import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/part.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/partial_manager.dart';
import 'package:mt32emu_dart/src/poly.dart';
import 'package:mt32emu_dart/src/report_handler.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:test/test.dart';

class FakeSynth implements SynthContext {
  final MemParams mem = MemParams(Uint8List(MemParams.size), 0);
  final ControlROMFeatureSet features = ControlROMFeatureSet();
  final ControlROMMap map = ControlROMMap(
    timbreRCount: 30,
    rhythmSettingsCount: 85,
  );
  final ReportHandler report = ReportHandler();
  final List<String> voiceEvents = [];
  int rhythmNotes = 0;
  int timbreSets = 0;
  late PartialManager pm;
  late List<Part> partList;
  Poly? aborting;

  @override
  SystemParam get system => mem.system;
  @override
  MemParams get mt32ram => mem;
  @override
  MemParams get mt32default => mem;
  @override
  ControlROMFeatureSet get controlROMFeatures => features;
  @override
  ControlROMMap get controlROMMap => map;
  @override
  List<PCMWaveEntry> get pcmWaves => [];
  @override
  Int16List get pcmROMData => Int16List(0);
  @override
  PartialManager get partialManager => pm;
  @override
  List<Part> get parts => partList;
  @override
  Part? getPart(int partNum) =>
      (partNum >= 0 && partNum < partList.length) ? partList[partNum] : null;
  @override
  Poly? get abortingPoly => aborting;
  @override
  set abortingPoly(Poly? value) => aborting = value;
  @override
  bool isAbortingPoly() => aborting != null;
  @override
  int getPartialCount() => 32;
  @override
  bool isNiceAmpRampEnabled() => false;
  @override
  bool isNicePanningEnabled() => false;
  @override
  bool isNicePartialMixingEnabled() => false;
  @override
  bool get reversedStereoEnabled => false;
  @override
  ReportHandler get reportHandler => report;
  @override
  void newTimbreSet(int partNum) => timbreSets++;
  @override
  void rhythmNotePlayed() => rhythmNotes++;
  @override
  void voicePartStateChanged(int partNum, bool activated) =>
      voiceEvents.add('$partNum:$activated');
  @override
  int getMasterTunePitchDelta() => 0;
  @override
  int nextTvpJitter() => 0;
}

void craftTimbre(
  MemParams mem,
  int slot,
  String name, {
  int partialMute = 0x0f,
}) {
  final timbre = mem.timbres(slot).timbre;
  timbre.common.name = name;
  timbre.common.partialMute = partialMute;
  timbre.common.noSustain = 0;
  timbre.common.partialStructure12 = 0;
  timbre.common.partialStructure34 = 0;
  for (var p = 0; p < 4; p++) {
    final partial = timbre.partial(p);
    partial.wg.waveform = 0;
    partial.wg.pcmWave = 0;
    partial.wg.pitchCoarse = 36;
    partial.tva.level = 80;
    partial.tva.setEnvTime(0, 0);
    partial.tva.setEnvLevel(0, 100);
    partial.tva.setEnvLevel(3, 100);
    partial.tvf.cutoff = 100;
    partial.tvf.setEnvLevel(3, 100);
  }
}

void copyTimbreToTemp(MemParams mem, int partNum, int slot) {
  final src = mem.timbres(slot).timbre;
  final dst = mem.timbreTemp(partNum);
  for (var i = 0; i < TimbreParam.size; i++) {
    dst.mem[dst.base + i] = src.mem[src.base + i];
  }
}

void craftPatch(PatchParam patch, int timbreNum, int benderRange) {
  patch.timbreGroup = 0;
  patch.timbreNum = timbreNum;
  patch.keyShift = 24;
  patch.fineTune = 50;
  patch.benderRange = benderRange;
  patch.assignMode = 2;
  patch.reverbSwitch = 0;
}

class Rig {
  final FakeSynth synth = FakeSynth();
  late final Part part;
  late final RhythmPart rhythm;

  Rig() {
    final mem = synth.mem;
    craftTimbre(mem, 0, 'TestInstr');
    craftTimbre(mem, 1, 'SecondIns');
    craftTimbre(mem, 128, 'DrumInstr');
    copyTimbreToTemp(mem, 0, 0);
    craftPatch(mem.patches(0), 0, 2);
    craftPatch(mem.patches(1), 1, 12);
    // Part 0 patchTemp mirrors patches(0).
    final patchTemp = mem.patchTemp(0);
    craftPatch(patchTemp.patch, 0, 2);
    patchTemp.outputLevel = 90;
    patchTemp.panpot = 7;
    // Rhythm patchTemp (part 8) defaults used by updatePitchBenderRange.
    final rhythmPatchTemp = mem.patchTemp(8);
    craftPatch(rhythmPatchTemp.patch, 0, 2);
    // Drum 0 (MIDI key 24) -> timbre 0 (abs 128); drum 1 unmapped.
    mem.rhythmTemp(0).timbre = 0;
    mem.rhythmTemp(0).outputLevel = 100;
    mem.rhythmTemp(0).panpot = 7;
    mem.rhythmTemp(1).timbre = 127;

    synth.partList = <Part>[
      Part(synth, 0),
      for (var i = 1; i < 8; i++) Part(synth, i),
      RhythmPart(synth, 8),
    ];
    part = synth.partList[0];
    rhythm = synth.partList[8] as RhythmPart;
    part.refresh();
    synth.pm = PartialManager(synth);
  }
}

void main() {
  group('PolyList', () {
    test('append, prepend, remove, takeFirst keep order', () {
      final list = PolyList();
      final a = Poly();
      final b = Poly();
      final c = Poly();
      expect(list.isEmpty(), isTrue);
      list.append(a);
      list.append(b);
      list.prepend(c);
      expect(list.getFirst(), same(c));
      expect(list.getLast(), same(b));
      expect(c.getNext(), same(a));
      expect(a.getNext(), same(b));
      expect(b.getNext(), isNull);
      list.remove(a);
      expect(c.getNext(), same(b));
      expect(list.takeFirst(), same(c));
      expect(list.getFirst(), same(b));
      expect(list.takeFirst(), same(b));
      expect(list.isEmpty(), isTrue);
    });
  });

  group('Part', () {
    test('noteOn allocates partials and rises active counts', () {
      final rig = Rig();
      rig.part.noteOn(60, 100);
      expect(rig.part.getActivePartialCount(), 4);
      expect(rig.part.getActiveNonReleasingPartialCount(), 4);
      final poly = rig.part.getFirstActivePoly();
      expect(poly, isNotNull);
      expect(poly!.getKey(), 60);
      expect(poly.getVelocity(), 100);
      expect(poly.getState(), PolyState.playing);
      expect(poly.canSustain(), isTrue);
    });

    test('noteOff without hold pedal releases the poly', () {
      final rig = Rig();
      rig.part.noteOn(60, 100);
      rig.part.noteOff(60);
      expect(rig.part.getFirstActivePoly()!.getState(), PolyState.releasing);
    });

    test('noteOff with hold pedal holds, pedal release decays', () {
      final rig = Rig();
      rig.part.setHoldPedal(true);
      rig.part.noteOn(62, 100);
      rig.part.noteOff(62);
      final poly = rig.part.getFirstActivePoly()!;
      expect(poly.getState(), PolyState.held);
      rig.part.setHoldPedal(false);
      expect(poly.getState(), PolyState.releasing);
    });

    test('allNotesOff releases sustaining polys; allSoundOff decays held', () {
      final rig = Rig();
      rig.part.noteOn(60, 100);
      rig.part.noteOn(64, 100);
      rig.part.allNotesOff();
      expect(rig.part.getActiveNonReleasingPartialCount(), 0);

      final rig2 = Rig();
      rig2.part.setHoldPedal(true);
      rig2.part.noteOn(60, 100);
      rig2.part.noteOff(60);
      expect(rig2.part.getFirstActivePoly()!.getState(), PolyState.held);
      rig2.part.allSoundOff();
      expect(rig2.part.getFirstActivePoly()!.getState(), PolyState.releasing);
    });

    test('setProgram recaches and refreshes current instruction', () {
      final rig = Rig();
      expect(rig.part.getCurrentInstr(), 'TestInstr');
      rig.part.setProgram(1);
      expect(rig.part.getAbsTimbreNum(), 1);
      expect(rig.part.getCurrentInstr(), 'SecondIns');
      // Bender range 12 from patch 1 -> 12 * 683.
      expect(rig.part.pitchBenderRange, 12 * 683);
    });

    test('setVolume/setExpression scale 0..127 to 0..100', () {
      final rig = Rig();
      rig.part.setVolume(127);
      expect(rig.part.getPatchTemp().outputLevel, 100);
      expect(rig.part.getVolume(), 100);
      rig.part.setVolume(64);
      expect(rig.part.getPatchTemp().outputLevel, 50); // 64*100~/127
      rig.part.setExpression(127);
      expect(rig.part.getExpression(), 100);
      rig.part.setExpression(0);
      expect(rig.part.getExpression(), 0);
      rig.part.setVolumeOverride(30);
      expect(rig.part.getVolume(), 30);
      expect(rig.part.getVolumeOverride(), 30);
    });

    test('pitch bender range comes from patch benderRange', () {
      final rig = Rig();
      // Patch 0 benderRange is 2 -> 2 * 683, applied by refresh().
      expect(rig.part.pitchBenderRange, 2 * 683);
      rig.part.setBend(8192);
      expect(rig.part.getPitchBend(), 0);
      rig.part.setBend(16383);
      // ((16383 - 8192) * 1366) >> 14 == 682.
      expect(rig.part.getPitchBend(), 682);
    });

    test('setDataEntryMSB updates bender range when RPN is 0', () {
      final rig = Rig();
      rig.part.setRPNMSB(0);
      rig.part.setRPNLSB(0);
      rig.part.setDataEntryMSB(30);
      expect(rig.part.getPatchTemp().patch.benderRange, 24);
      expect(rig.part.pitchBenderRange, 24 * 683);
    });

    test('reset clears controllers and sounds off', () {
      final rig = Rig();
      rig.part.noteOn(60, 100);
      rig.part.setModulation(77);
      rig.part.reset();
      expect(rig.part.getModulation(), 0);
      expect(rig.part.getExpression(), 100);
      expect(rig.part.getPitchBend(), 0);
      expect(rig.part.getFirstActivePoly()!.getState(), PolyState.releasing);
    });
  });

  group('RhythmPart', () {
    test('noteOn maps drum key via rhythmTemp', () {
      final rig = Rig();
      rig.rhythm.noteOn(24, 100);
      expect(rig.rhythm.getActivePartialCount(), 4);
      expect(rig.rhythm.getCurrentInstr(), 'DrumInstr');
      expect(rig.rhythm.getFirstActivePoly()!.getKey(), 24);
      expect(rig.synth.rhythmNotes, 1);
    });

    test('noteOn rejects unmapped keys', () {
      final rig = Rig();
      rig.rhythm.noteOn(25, 100); // rhythmTemp timbre 127 = OFF
      expect(rig.rhythm.getActivePartialCount(), 0);
      expect(rig.rhythm.getFirstActivePoly(), isNull);
      rig.rhythm.noteOn(10, 100); // below valid range
      expect(rig.rhythm.getActivePartialCount(), 0);
    });

    test('noteOff stops the drum poly', () {
      final rig = Rig();
      rig.rhythm.noteOn(24, 100);
      rig.rhythm.noteOff(24);
      expect(rig.rhythm.getFirstActivePoly()!.getState(), PolyState.releasing);
    });
  });
}
