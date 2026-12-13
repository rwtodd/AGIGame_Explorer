import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/partial.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/partial_manager.dart';
import 'package:mt32emu_dart/src/part.dart';
import 'package:mt32emu_dart/src/poly.dart';
import 'package:mt32emu_dart/src/report_handler.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:mt32emu_dart/src/tables.dart';
import 'package:test/test.dart';

// Fakes for the Synth/Part slices Partial touches (pattern from
// tva_test.dart), extended with mt32ram / pcmWaves / pcmROMData and the
// real PartialManager (getPartialCount() == 4 keeps its table small).
// Poly is the real ported class.
class FakeSynth implements SynthContext {
  @override
  final MemParams mt32ram;
  final ControlROMFeatureSet features = ControlROMFeatureSet();
  final ControlROMMap _controlROMMap = ControlROMMap(pcmCount: 64);
  final List<PCMWaveEntry> _pcmWaves;
  final Int16List _pcmROMData;

  late List<Part> partsList;
  @override
  late PartialManager partialManager;

  FakeSynth(this.mt32ram, this._pcmWaves, this._pcmROMData);

  @override
  SystemParam get system => mt32ram.system;
  @override
  ControlROMFeatureSet get controlROMFeatures => features;
  @override
  ControlROMMap get controlROMMap => _controlROMMap;
  @override
  List<PCMWaveEntry> get pcmWaves => _pcmWaves;
  @override
  Int16List get pcmROMData => _pcmROMData;
  @override
  List<Part> get parts => partsList;
  @override
  int getPartialCount() => 4;
  @override
  bool isNiceAmpRampEnabled() => false;
  @override
  bool isNicePanningEnabled() => false;
  @override
  bool isNicePartialMixingEnabled() => false;
  @override
  bool get reversedStereoEnabled => false;
  @override
  int getMasterTunePitchDelta() => 0;
  @override
  int nextTvpJitter() => 0;
  @override
  MemParams get mt32default => mt32ram;
  @override
  Part? getPart(int partNum) =>
      (partNum >= 0 && partNum < partsList.length) ? partsList[partNum] : null;
  @override
  Poly? abortingPoly;
  @override
  bool isAbortingPoly() => abortingPoly != null;
  @override
  ReportHandler get reportHandler => throw UnimplementedError('reportHandler');
  @override
  void newTimbreSet(int partNum) {}
  @override
  void rhythmNotePlayed() {}
  @override
  void voicePartStateChanged(int partNum, bool activated) {}
}

class FakePart implements PartContext {
  final FakeSynth synth;
  final PatchTemp patchTemp;
  int volume = 100;
  int expression = 100;

  FakePart(this.synth, this.patchTemp) {
    patchTemp.panpot = 7;
    patchTemp.patch.fineTune = 50;
    patchTemp.patch.keyShift = 24;
  }

  @override
  FakeSynth getSynth() => synth;
  @override
  int getVolume() => volume;
  @override
  int getExpression() => expression;
  @override
  int getPitchBend() => 0;
  @override
  int getModulation() => 0;
  @override
  PatchTemp getPatchTemp() => patchTemp;
  @override
  void partialDeactivated(PolyContext poly) {}
  @override
  void polyStateChanged(PolyState oldState, PolyState newState) {}
}

/// One Partial wired to fakes, with a configurable PatchCache.
class Rig {
  final MemParams memParams = MemParams(Uint8List(MemParams.size), 0);
  final List<PCMWaveEntry> pcmWaves = List<PCMWaveEntry>.generate(
    256,
    (_) => PCMWaveEntry(),
  );
  final Int16List pcmROMData = Int16List(8192);
  late final FakeSynth synth;
  late final PartialManager partialManager;
  late final FakePart part;
  late final Poly poly;
  late final Partial partial;

  Rig() {
    memParams.system.masterVol = 100;
    for (var i = 0; i < pcmROMData.length; i++) {
      pcmROMData[i] = 10000;
    }
    synth = FakeSynth(memParams, pcmWaves, pcmROMData);
    synth.partsList = List<Part>.generate(9, (i) => Part(synth, i));
    partialManager = PartialManager(synth);
    synth.partialManager = partialManager;
    part = FakePart(synth, PatchTemp(Uint8List(PatchTemp.size), 0));
    poly = Poly();
    poly.setPart(part);
    partial = Partial(synth, 2);
    poly.reset(60, 64, true, [partial, null, null, null]);
  }

  /// A PatchCache whose srcPartial is a copy of a configured
  /// PartialParam (as upstream builds it), sustaining at a healthy
  /// level so a render produces non-silent output.
  PatchCache makeCache({bool pcm = false, bool reverb = false}) {
    final param = PartialParam(Uint8List(PartialParam.size), 0);
    param.wg.pitchCoarse = 36;
    param.wg.pitchFine = 50;
    param.wg.pitchKeyfollow = 3;
    param.wg.waveform = 0;
    param.wg.pulseWidth = 50;
    param.wg.pulseWidthVeloSensitivity = 7;
    for (var i = 0; i < 5; i++) {
      param.pitchEnv.setLevel(i, 50);
      if (i < 4) param.pitchEnv.setTime(i, 10);
    }
    param.pitchEnv.veloSensitivity = 0;
    param.pitchEnv.depth = 0;
    param.tvf.cutoff = 100;
    param.tvf.resonance = 0;
    param.tvf.keyfollow = 8;
    for (var i = 0; i < 5; i++) {
      param.tvf.setEnvTime(i, 0);
      if (i < 4) param.tvf.setEnvLevel(i, 0);
    }
    param.tva.level = 100;
    param.tva.veloSensitivity = 50;
    param.tva.biasPoint1 = 0;
    param.tva.biasLevel1 = 0;
    param.tva.biasPoint2 = 0;
    param.tva.biasLevel2 = 0;
    param.tva.setEnvTime(0, 0);
    param.tva.setEnvTime(1, 10);
    param.tva.setEnvTime(2, 10);
    param.tva.setEnvTime(3, 10);
    param.tva.setEnvTime(4, 10);
    param.tva.setEnvLevel(0, 10);
    param.tva.setEnvLevel(1, 10);
    param.tva.setEnvLevel(2, 10);
    param.tva.setEnvLevel(3, 50);

    final src = PartialParam(Uint8List(PartialParam.size), 0);
    src.mem.setAll(0, param.mem);
    return PatchCache(
      pcmPartial: pcm,
      pcm: 5,
      waveform: 0,
      structureMix: 0,
      structurePosition: 0,
      reverb: reverb,
      srcPartial: src,
      partialParam: param,
    );
  }

  void start(PatchCache cache) {
    partial.activate(0);
    partial.startPartial(part, poly, cache, null, null);
  }
}

void main() {
  setUpAll(() {
    // Partial's constructor already calls ensureTables(); this is just
    // to build Tables.instance once up front.
    Tables.instance;
  });

  test('activate/deactivate owner bookkeeping', () {
    final rig = Rig();
    expect(rig.partial.isActive(), isFalse);
    expect(rig.partial.getOwnerPart(), -1);
    expect(rig.partial.debugGetPartialNum(), 2);

    // startPartial is what links the poly upstream (activate() alone
    // only marks ownership), so start properly, then check owner 0.
    rig.start(rig.makeCache());
    expect(rig.partial.isActive(), isTrue);
    expect(rig.partial.getOwnerPart(), 0);

    // Free one slot in the real PartialManager so its
    // partialDeactivated(index) record is observable.
    final allocated = rig.partialManager.allocPartial(0);
    expect(allocated, isNotNull);
    expect(rig.partialManager.inactivePartialCount, 3);

    rig.partial.deactivate();
    expect(rig.partial.isActive(), isFalse);
    expect(rig.partial.getOwnerPart(), -1);
    // Notified the manager with this partial's index.
    expect(rig.partialManager.inactivePartialCount, 4);
    expect(rig.partialManager.inactivePartials[3], 2);
    // Notified its poly (the partial was the poly's only one).
    expect(rig.poly.getActivePartialCount(), 0);

    // Deactivating again is a no-op.
    rig.partial.deactivate();
    expect(rig.partialManager.inactivePartialCount, 4);
  });

  test('synth (square) partial renders non-silent output', () {
    final rig = Rig();
    rig.start(rig.makeCache());
    expect(rig.partial.isPCM(), isFalse);
    expect(rig.partial.getPoly(), same(rig.poly));

    final left = Int16List(512);
    final right = Int16List(512);
    expect(rig.partial.produceOutput(left, right, 512), isTrue);
    expect(rig.partial.alreadyOutputed, isTrue);
    expect(left.any((s) => s != 0), isTrue);
    expect(right.any((s) => s != 0), isTrue);

    // A second run without a restart produces nothing.
    final left2 = Int16List(16);
    final right2 = Int16List(16);
    expect(rig.partial.produceOutput(left2, right2, 16), isFalse);
  });

  test('PCM partial renders output from synthetic PCM data', () {
    final rig = Rig();
    final struct = ControlROMPCMStruct(
      pos: 0,
      len: 1024,
      pitchLSB: 13,
      pitchMSB: 145,
    );
    rig.pcmWaves[5] = PCMWaveEntry(
      addr: 0,
      len: 1024,
      loop: true,
      controlROMPCMStruct: struct,
    );

    // Near-full-scale PCM data: at this rig's TVA level the default
    // 10000 fill stays below the LA32 log-domain silence threshold
    // (logValue saturates at 65535), exactly as upstream behaves.
    rig.pcmROMData.fillRange(0, rig.pcmROMData.length, 30000);
    rig.start(rig.makeCache(pcm: true));
    expect(rig.partial.isPCM(), isTrue);
    expect(rig.partial.getControlROMPCMStruct(), same(struct));

    final left = Int16List(512);
    final right = Int16List(512);
    expect(rig.partial.produceOutput(left, right, 512), isTrue);
    expect(left.any((s) => s != 0), isTrue);
    expect(right.any((s) => s != 0), isTrue);
  });

  test('shouldReverb follows patchCache.reverb', () {
    final rig = Rig();
    expect(rig.partial.shouldReverb(), isFalse); // inactive

    final cache = rig.makeCache(reverb: true);
    rig.start(cache);
    expect(rig.partial.shouldReverb(), isTrue);

    cache.reverb = false;
    expect(rig.partial.shouldReverb(), isFalse);

    cache.reverb = true;
    rig.partial.deactivate();
    expect(rig.partial.shouldReverb(), isFalse); // inactive again
  });
}
