import 'dart:typed_data';

import 'package:mt32emu_dart/src/la32_ramp.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:mt32emu_dart/src/tables.dart';
import 'package:mt32emu_dart/src/tva.dart';
import 'package:test/test.dart';

// Fakes for the Synth/Poly/Part/Partial slices TVA touches. The synth's
// system parameters live in a real MemParams buffer, exactly as upstream
// reads mt32ram.system.
class FakeSynth implements SynthContext {
  @override
  final SystemParam system;
  final ControlROMFeatureSet features = ControlROMFeatureSet();
  bool niceAmpRamp = false;

  FakeSynth(this.system);

  @override
  ControlROMFeatureSet get controlROMFeatures => features;
  @override
  bool isNiceAmpRampEnabled() => niceAmpRamp;
  @override
  int getMasterTunePitchDelta() => 0;
  @override
  int nextTvpJitter() => 0;
}

class FakePoly implements PolyContext {
  int key = 60;
  int velocity = 64;
  bool sustain = true;

  @override
  int getKey() => key;
  @override
  int getVelocity() => velocity;
  @override
  bool canSustain() => sustain;
}

class FakePart implements PartContext {
  final FakeSynth synth;
  final PatchTemp patchTemp;
  int volume;
  int expression;

  FakePart(this.synth, this.patchTemp, this.volume, this.expression);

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
}

class FakePartial implements PartialContext {
  final FakeSynth synth;
  final FakePoly poly;
  late TVA tva;
  bool ringNoMix = false;
  bool ringSlave = false;

  FakePartial(this.synth, this.poly);

  @override
  FakeSynth getSynth() => synth;
  @override
  FakePoly getPoly() => poly;
  @override
  bool isRingModulatingNoMix() => ringNoMix;
  @override
  bool isRingModulatingSlave() => ringSlave;
  @override
  bool isPCM() => false;
  @override
  ControlROMPCMStruct? getControlROMPCMStruct() => null;
  @override
  TVA getTVA() => tva;
}

/// One TVA + ramp wired to fakes, with a configurable PartialParam.
///
/// Defaults make calcBasicAmp easy to compute by hand: key 60 with both
/// bias points 0 takes the low branch, where bias = 0 + 33 - 60 < 0, so
/// both bias subtractions are 0. veloSensitivity 50 gives velocity
/// subtraction 0, and resonance 0 subtracts nothing.
class Rig {
  final MemParams memParams = MemParams(Uint8List(MemParams.size), 0);
  final FakePoly poly = FakePoly();
  final LA32Ramp ramp = LA32Ramp();
  late final FakeSynth synth;
  late final FakePart part;
  late final FakePartial partial;
  late final TVA tva;
  late final PartialParam partialParam;
  final RhythmTemp? rhythmTemp;

  Rig({
    int masterVol = 100,
    int volume = 100,
    int expression = 100,
    int tvaLevel = 100,
    int rhythmLevel = 100,
    bool useRhythm = false,
    List<int> envTimes = const [10, 10, 10, 10, 10],
    List<int> envLevels = const [10, 20, 30, 40],
  }) : rhythmTemp = useRhythm
           ? RhythmTemp(Uint8List(RhythmTemp.size), 0)
           : null {
    memParams.system.masterVol = masterVol;
    synth = FakeSynth(memParams.system);
    part = FakePart(
      synth,
      PatchTemp(Uint8List(PatchTemp.size), 0),
      volume,
      expression,
    );
    partial = FakePartial(synth, poly);
    tva = TVA(partial, ramp);
    partial.tva = tva;

    partialParam = PartialParam(Uint8List(PartialParam.size), 0);
    partialParam.tva.level = tvaLevel;
    partialParam.tva.veloSensitivity = 50;
    partialParam.tva.biasPoint1 = 0;
    partialParam.tva.biasLevel1 = 0;
    partialParam.tva.biasPoint2 = 0;
    partialParam.tva.biasLevel2 = 0;
    partialParam.tva.envTimeKeyfollow = 0;
    partialParam.tva.envTimeVeloSensitivity = 0;
    for (var i = 0; i < 5; i++) {
      partialParam.tva.setEnvTime(i, envTimes[i]);
    }
    for (var i = 0; i < 4; i++) {
      partialParam.tva.setEnvLevel(i, envLevels[i]);
    }
    partialParam.tvf.resonance = 0;
    rhythmTemp?.outputLevel = rhythmLevel;
  }

  void reset() => tva.reset(part, partialParam, rhythmTemp);

  /// Drives the ramp exactly as a Partial would: step nextValue until
  /// checkInterrupt fires, then handleInterrupt. Returns the ramp value
  /// at the interrupt (the settled target, target << 18).
  int driveOneInterrupt() {
    for (var i = 0; i < 2000000; i++) {
      final v = ramp.nextValue();
      if (ramp.checkInterrupt()) {
        tva.handleInterrupt();
        return v;
      }
    }
    fail('no TVA interrupt within step budget');
  }
}

void main() {
  setUpAll(() {
    LA32Ramp.initTables(Tables.instance);
    TVA.initTables(Tables.instance);
  });

  test('reset with envTime[0] != 0 enters BASIC then ATTACK on interrupt', () {
    final rig = Rig();
    rig.reset();

    expect(rig.tva.getPhase(), tvaPhaseBasic);
    expect(rig.tva.isPlaying(), isTrue);

    // BASIC targets the base amp with an instant (fast descending)
    // ramp, so the first interrupt arrives with the ramp settled at
    // the base amp: 155 with all subtractions 0 (see Rig), << 18.
    final settled = rig.driveOneInterrupt();
    expect(settled, 155 << 18);
    expect(rig.tva.getPhase(), tvaPhaseAttack);
    expect(rig.tva.isPlaying(), isTrue);
  });

  test('sustain holds, then startDecay releases to DEAD', () {
    final rig = Rig();
    rig.reset();

    final phases = [rig.tva.getPhase()];
    for (var i = 0; i < 5; i++) {
      rig.driveOneInterrupt();
      phases.add(rig.tva.getPhase());
    }
    expect(phases, [
      tvaPhaseBasic,
      tvaPhaseAttack,
      tvaPhase2,
      tvaPhase3,
      tvaPhase4,
      tvaPhaseSustain,
    ]);
    // Sustain ramp has increment 0: the value holds at
    // base amp 155 + envLevel[3] 40 = 195, << 18.
    expect(rig.ramp.nextValue(), 195 << 18);
    expect(rig.tva.isPlaying(), isTrue);

    rig.tva.startDecay();
    expect(rig.tva.getPhase(), tvaPhaseRelease);
    expect(rig.tva.isPlaying(), isTrue);
    // Release ramp targets 0 descending, so the next step drops.
    expect(rig.ramp.nextValue(), lessThan(195 << 18));

    final settled = rig.driveOneInterrupt();
    expect(settled, 0);
    expect(rig.tva.getPhase(), tvaPhaseDead);
    expect(rig.tva.isPlaying(), isFalse);
  });

  test('envLevel[3] == 0 aborts the partial at sustain entry', () {
    final rig = Rig(envLevels: const [10, 20, 30, 0]);
    rig.reset();

    final phases = [rig.tva.getPhase()];
    var guard = 0;
    while (rig.tva.isPlaying() && guard++ < 20) {
      rig.driveOneInterrupt();
      phases.add(rig.tva.getPhase());
    }
    // The all-levels-zero shortcut sends phase 4 to target 0, and
    // entering SUSTAIN with envLevel[3] == 0 ends the partial there.
    expect(phases, [
      tvaPhaseBasic,
      tvaPhaseAttack,
      tvaPhase2,
      tvaPhase3,
      tvaPhase4,
      tvaPhaseSustain,
    ]);
    expect(rig.tva.isPlaying(), isFalse);
    expect(rig.ramp.nextValue(), 0);
  });

  test('startAbort reaches DEAD and ends playing', () {
    final rig = Rig();
    rig.reset();
    rig.driveOneInterrupt(); // BASIC -> ATTACK.
    expect(rig.tva.getPhase(), tvaPhaseAttack);

    rig.tva.startAbort();
    expect(rig.tva.getPhase(), tvaPhaseRelease);
    expect(rig.tva.isPlaying(), isTrue);

    // Abort targets amp 64 with the fastest descending increment.
    final settled = rig.driveOneInterrupt();
    expect(settled, 64 << 18);
    expect(rig.tva.getPhase(), tvaPhaseDead);
    expect(rig.tva.isPlaying(), isFalse);
  });

  test('masterVol, output levels and tva.level change the ramp target', () {
    // Upstream calcBasicAmp, with bias = velo = resonance = 0 (Rig):
    //   amp = 155
    //   amp -= masterVolToAmpSubtraction[masterVol]
    //   amp -= levelToAmpSubtraction[partVolume]
    //   amp -= levelToAmpSubtraction[expression]
    //   amp -= levelToAmpSubtraction[rhythmTemp.outputLevel] (if rhythm)
    //   amp -= levelToAmpSubtraction[tva.level]
    // Table values (Tables.instance): masterVolSub[30] = 27,
    // levelSub[30] = 66, levelSub[50] = 38, levelSub[100] = 0,
    // masterVolSub[100] = 0. Hence, by hand:
    //   base:       155 - 0  - 0  - 0  - 0  = 155
    //   masterVol30:155 - 27 - 0  - 0  - 0  = 128
    //   volume30:   155 - 0  - 66 - 0  - 0  = 89
    //   expr50:     155 - 0  - 0  - 38 - 0  = 117
    //   rhythm30:   155 - 0  - 0  - 0  - 66 - 0 = 89
    //   tvaLevel30: 155 - 0  - 0  - 0  - 66 = 89
    final tables = Tables.instance;
    int expectedBasicAmp({
      required int masterVol,
      required int volume,
      required int expression,
      required int tvaLevel,
      int? rhythmLevel,
    }) {
      var amp = 155;
      amp -= tables.masterVolToAmpSubtraction[masterVol];
      if (amp < 0) return 0;
      amp -= tables.levelToAmpSubtraction[volume];
      if (amp < 0) return 0;
      amp -= tables.levelToAmpSubtraction[expression];
      if (amp < 0) return 0;
      if (rhythmLevel != null) {
        amp -= tables.levelToAmpSubtraction[rhythmLevel];
        if (amp < 0) return 0;
      }
      amp -= tables.levelToAmpSubtraction[tvaLevel];
      if (amp < 0) return 0;
      return amp;
    }

    final cases = <(String, Rig, int)>[
      (
        'base',
        Rig(
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        155,
      ),
      (
        'masterVol=30',
        Rig(
          masterVol: 30,
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        128,
      ),
      (
        'volume=30',
        Rig(
          volume: 30,
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        89,
      ),
      (
        'expression=50',
        Rig(
          expression: 50,
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        117,
      ),
      (
        'rhythm outputLevel=30',
        Rig(
          useRhythm: true,
          rhythmLevel: 30,
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        89,
      ),
      (
        'tva.level=30',
        Rig(
          tvaLevel: 30,
          envTimes: const [0, 10, 10, 10, 10],
          envLevels: const [0, 20, 30, 40],
        ),
        89,
      ),
    ];

    for (final (name, rig, handExpected) in cases) {
      // Cross-check the hand arithmetic against the formula helper.
      expect(
        expectedBasicAmp(
          masterVol: rig.memParams.system.masterVol,
          volume: rig.part.volume,
          expression: rig.part.expression,
          tvaLevel: rig.partialParam.tva.level,
          rhythmLevel: rig.rhythmTemp?.outputLevel,
        ),
        handExpected,
        reason: name,
      );

      rig.reset();
      // envTime[0] == 0: reset goes straight to the ATTACK target,
      // here basicAmp + envLevel[0] (0), with a fast descending ramp.
      expect(rig.tva.getPhase(), tvaPhaseAttack, reason: name);
      final settled = rig.driveOneInterrupt();
      expect(settled, handExpected << 18, reason: name);
    }
  });
}
