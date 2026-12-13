// Pure-Dart port tests for TVP (lib/src/tvp.dart), munt libmt32emu 2.8.4.
//
// Base-pitch expectations below are computed by hand from the upstream
// calcBasePitch() formula (TVP.cpp):
//   base = round((key-60)*4096/12) via keyToPitchTable, then
//   base = (base * pitchKeyfollowMult[pitchKeyfollow]) >> 13
//   base += (pitchCoarse-36)*4096/12        (integer division)
//   base += (pitchFine-50)*4096/1200        (integer division)
//   [+ coarseToPitch(keyShift+12) if quirkKeyShift]
//   [+ fineToPitch(patchFineTune)]
//   [+ ((pitchMSB<<8)|pitchLSB) if PCM struct, else 37133 (square,
//     waveform even) or 33037 (saw, waveform odd)]
//   [clamp 0..59392, or & 0xFFFF if quirkBasePitchOverflow]
// Table entries used: index12=4096 (key 72/48), index67=22869 (key 127).

import 'dart:typed_data';

import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:mt32emu_dart/src/tva.dart';
import 'package:mt32emu_dart/src/tvp.dart';
import 'package:test/test.dart';

/// Scripted SynthContext stub. Jitter is returned from [jitterScript]
/// cyclically (or always 0 when the script is empty), standing in for
/// the port's per-instance PRNG replacing upstream libc rand() & 3.
class FakeSynth implements SynthContext {
  @override
  final SystemParam system = SystemParam(Uint8List(SystemParam.size), 0);

  @override
  final ControlROMFeatureSet controlROMFeatures;

  int masterTunePitchDelta = 0;
  List<int> jitterScript = const [];
  int jitterCalls = 0;

  FakeSynth({ControlROMFeatureSet? features})
    : controlROMFeatures = features ?? ControlROMFeatureSet();

  @override
  bool isNiceAmpRampEnabled() => false;

  @override
  int getMasterTunePitchDelta() => masterTunePitchDelta;

  @override
  int nextTvpJitter() {
    jitterCalls++;
    if (jitterScript.isEmpty) return 0;
    return jitterScript[(jitterCalls - 1) % jitterScript.length] & 3;
  }
}

class FakePoly implements PolyContext {
  int key;
  int velocity;
  FakePoly(this.key, this.velocity);

  @override
  int getKey() => key;

  @override
  int getVelocity() => velocity;

  @override
  bool canSustain() => true;
}

class FakePart implements PartContext {
  final FakeSynth synth;
  int pitchBend = 0;
  int modulation = 0;
  final PatchTemp patchTemp;

  FakePart(this.synth, this.patchTemp);

  @override
  SynthContext getSynth() => synth;

  @override
  int getVolume() => 100;

  @override
  int getExpression() => 100;

  @override
  int getPitchBend() => pitchBend;

  @override
  int getModulation() => modulation;

  @override
  PatchTemp getPatchTemp() => patchTemp;
}

/// TVP only calls recalcSustain() on its TVA; everything else is routed
/// to noSuchMethod so the fake stays valid whatever TVA grows.
class FakeTVA implements TVA {
  int recalcSustainCalls = 0;

  @override
  void recalcSustain() {
    recalcSustainCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');
}

class FakePartial implements PartialContext {
  final FakeSynth synth;
  final FakePoly poly;
  final bool pcm;
  final ControlROMPCMStruct? pcmStruct;
  final FakeTVA tva = FakeTVA();

  FakePartial(this.synth, this.poly, {this.pcm = false, this.pcmStruct});

  @override
  SynthContext getSynth() => synth;

  @override
  PolyContext getPoly() => poly;

  @override
  bool isRingModulatingNoMix() => false;

  @override
  bool isRingModulatingSlave() => false;

  @override
  bool isPCM() => pcm;

  @override
  ControlROMPCMStruct? getControlROMPCMStruct() => pcmStruct;

  @override
  TVA getTVA() => tva;
}

/// Builds a TVP wired to fakes. Defaults give zero coarse/fine/keyShift
/// offsets (coarse 36, fine 50, keyShift 24, fineTune 50) and unit
/// keyfollow (index 11 = 8192), so basePitch = keyToPitch(key) + 37133
/// for a square wave unless overridden.
class Fixture {
  late final FakeSynth synth;
  late final FakePoly poly;
  late final FakePart part;
  late final PartialParam partialParam;
  late final PatchTemp patchTemp;
  late final FakePartial partial;
  late final TVP tvp;

  Fixture({
    int key = 60,
    int velocity = 100,
    ControlROMFeatureSet? features,
    bool pcm = false,
    ControlROMPCMStruct? pcmStruct,
    void Function(PartialParam p)? tweakParam,
    void Function(PatchTemp p)? tweakPatch,
  }) {
    synth = FakeSynth(features: features);
    poly = FakePoly(key, velocity);
    patchTemp = PatchTemp(Uint8List(PatchTemp.size), 0);
    patchTemp.patch.keyShift = 24; // coarseToPitch(24+12) = 0
    patchTemp.patch.fineTune = 50; // fineToPitch(50) = 0
    tweakPatch?.call(patchTemp);
    part = FakePart(synth, patchTemp);

    partialParam = PartialParam(Uint8List(PartialParam.size), 0);
    partialParam.wg.pitchCoarse = 36;
    partialParam.wg.pitchFine = 50;
    partialParam.wg.pitchKeyfollow = 11;
    partialParam.wg.pitchBenderEnabled = 0;
    partialParam.wg.waveform = 0;
    // Neutral pitch envelope: zero offsets, instant-ish segments.
    partialParam.pitchEnv.depth = 0;
    partialParam.pitchEnv.veloSensitivity = 0;
    partialParam.pitchEnv.timeKeyfollow = 0;
    for (var i = 0; i < 4; i++) {
      partialParam.pitchEnv.setTime(i, 1);
    }
    for (var i = 0; i < 5; i++) {
      partialParam.pitchEnv.setLevel(i, 50);
    }
    partialParam.pitchLFO.rate = 50;
    partialParam.pitchLFO.depth = 0;
    partialParam.pitchLFO.modSensitivity = 0;
    tweakParam?.call(partialParam);

    partial = FakePartial(synth, poly, pcm: pcm, pcmStruct: pcmStruct);
    tvp = TVP(partial);
    tvp.reset(part, partialParam);
  }

  /// Drives nextPitch() [n] times, returning every pitch produced.
  List<int> drive(int n) => [for (var i = 0; i < n; i++) tvp.nextPitch()];
}

void main() {
  group('basePitch (hand-computed from upstream calcBasePitch)', () {
    test('key 60, neutral params, square: 0 + 37133', () {
      expect(Fixture().tvp.getBasePitch(), 37133);
    });

    test('key 72: keyToPitchTable[12]=4096, +37133', () {
      expect(Fixture(key: 72).tvp.getBasePitch(), 41229);
    });

    test('key 48: -4096 + 37133', () {
      expect(Fixture(key: 48).tvp.getBasePitch(), 33037);
    });

    test('key 60 sawtooth (waveform 1): +33037', () {
      final f = Fixture(tweakParam: (p) => p.wg.waveform = 1);
      expect(f.tvp.getBasePitch(), 33037);
    });

    test('key 60 coarse 48 (+4096) and fine 62 (+40)', () {
      // coarseToPitch(48) = 12*4096/12 = 4096
      // fineToPitch(62) = 12*4096/1200 = 49152/1200 = 40 (truncated)
      final f = Fixture(
        tweakParam: (p) {
          p.wg.pitchCoarse = 48;
          p.wg.pitchFine = 62;
        },
      );
      expect(f.tvp.getBasePitch(), 37133 + 4096 + 40);
    });

    test('keyfollow 0 (mult 0) flattens key 72 to base of key 60', () {
      final f = Fixture(
        key: 72,
        tweakParam: (p) => p.wg.pitchKeyfollow = 3, // mult 0
      );
      expect(f.tvp.getBasePitch(), 37133);
    });

    test('keyfollow 15 (mult 8198): 4096*8198>>13 = 4099', () {
      // 4096*8198 = 33554432 + 24576 = 33579008; >>13 = 4099 exactly.
      final f = Fixture(key: 72, tweakParam: (p) => p.wg.pitchKeyfollow = 15);
      expect(f.tvp.getBasePitch(), 4099 + 37133);
    });

    test('keyfollow 12 (mult 10240 = 1.25): 4096*10240>>13 = 5120', () {
      final f = Fixture(key: 72, tweakParam: (p) => p.wg.pitchKeyfollow = 12);
      expect(f.tvp.getBasePitch(), 5120 + 37133);
    });

    test('quirkKeyShift adds coarseToPitch(keyShift+12)', () {
      // keyShift 36 -> coarseToPitch(48) = 4096; without the quirk: 0.
      final withQuirk = Fixture(
        features: ControlROMFeatureSet(quirkKeyShift: true),
        tweakPatch: (p) => p.patch.keyShift = 36,
      );
      expect(withQuirk.tvp.getBasePitch(), 37133 + 4096);

      final without = Fixture(tweakPatch: (p) => p.patch.keyShift = 36);
      expect(without.tvp.getBasePitch(), 37133);
    });

    test('patch fineTune 62 adds fineToPitch = 40', () {
      final f = Fixture(tweakPatch: (p) => p.patch.fineTune = 62);
      expect(f.tvp.getBasePitch(), 37133 + 40);
    });

    test('PCM struct pitch bytes replace the waveform constant', () {
      // (0x90 << 8) | 0x00 = 36864; no 37133 added.
      final f = Fixture(
        pcm: true,
        pcmStruct: ControlROMPCMStruct(len: 2, pitchMSB: 0x90, pitchLSB: 0x00),
      );
      expect(f.tvp.getBasePitch(), 36864);
    });

    test('above-range basePitch clamps to 59392', () {
      // key 127: 22869; coarse 96: 60*4096/12 = 20480; +37133 = 80482.
      final f = Fixture(key: 127, tweakParam: (p) => p.wg.pitchCoarse = 96);
      expect(f.tvp.getBasePitch(), 59392);
    });

    test('quirkBasePitchOverflow wraps & 0xFFFF instead of clamping', () {
      // Same 80482 as above; 80482 & 0xFFFF = 80482 - 65536 = 14946.
      final f = Fixture(
        key: 127,
        features: ControlROMFeatureSet(quirkBasePitchOverflow: true),
        tweakParam: (p) => p.wg.pitchCoarse = 96,
      );
      expect(f.tvp.getBasePitch(), 80482 & 0xFFFF);
    });
  });

  group('master tune (updatePitch path)', () {
    test('getMasterTunePitchDelta is added for non-PCM partials', () {
      final f = Fixture();
      f.synth.masterTunePitchDelta = 100;
      // First nextPitch runs process()->phase0->...->updatePitch().
      expect(f.tvp.nextPitch(), 37133 + 100);
    });

    test('PCM partial with odd len ignores master tune delta', () {
      final f = Fixture(
        pcm: true,
        pcmStruct: ControlROMPCMStruct(
          len: 3, // odd -> master tune not applied
          pitchMSB: 0x90,
          pitchLSB: 0,
        ),
      );
      f.synth.masterTunePitchDelta = 100;
      expect(f.tvp.nextPitch(), 36864);
    });
  });

  group('pitch envelope and LFO', () {
    test('envelope reaches target offset at sustain level', () {
      // depth 10, veloSensitivity 0 -> veloMult 21845.
      // level 100: (100-50)*21845 >> (16-10) = 1092250>>6 = 17066.
      final f = Fixture(
        tweakParam: (p) {
          p.pitchEnv.depth = 10;
          for (var i = 0; i < 5; i++) {
            p.pitchEnv.setLevel(i, 100);
          }
          p.pitchEnv.setLevel(0, 50); // start at offset 0
        },
      );
      final pitches = f.drive(5000);
      expect(pitches.last, 37133 + 17066);
      expect(pitches.first, 37133); // reset() seeds pitch = basePitch
    });

    test('LFO oscillates across basePitch when depth > 0', () {
      // Envelope levels all 50 (offset 0); LFO:
      // newLFO = ((modulation 127 * modSens 100) >> 7 + depth 20) << 1
      //        = (99 + 20) << 1 = 238, sign alternating per swing.
      final f = Fixture(
        tweakParam: (p) {
          p.pitchEnv.depth = 10;
          for (var i = 0; i < 4; i++) {
            p.pitchEnv.setTime(i, 0); // cascade to sustain immediately
          }
          p.pitchLFO.rate = 100;
          p.pitchLFO.depth = 20;
          p.pitchLFO.modSensitivity = 100;
        },
      );
      f.part.modulation = 127;
      final base = f.tvp.getBasePitch();
      final pitches = f.drive(20000);
      final maxPitch = pitches.reduce((a, b) => a > b ? a : b);
      final minPitch = pitches.reduce((a, b) => a < b ? a : b);
      expect(maxPitch, greaterThan(base + 100));
      expect(minPitch, lessThan(base - 100));
      expect(maxPitch, lessThanOrEqualTo(base + 238));
      expect(minPitch, greaterThanOrEqualTo(base - 238));
      // Swing passes back through (near) basePitch each cycle.
      final closest = pitches
          .map((p) => (p - base).abs())
          .reduce((a, b) => a < b ? a : b);
      expect(closest, lessThan(50));
    });

    test('depth 0, levels 50, LFO depth 0: pitch stays at basePitch', () {
      final f = Fixture(
        tweakParam: (p) {
          // pitchEnv.depth is already 0 and all levels 50 in Fixture;
          // the LFO contributes ((mod*modSens)>>7 + depth)<<1, so both
          // its depth and mod sensitivity must be 0 for a flat pitch.
          p.pitchLFO.rate = 100;
          p.pitchLFO.depth = 0;
          p.pitchLFO.modSensitivity = 0;
        },
      );
      f.part.modulation = 127;
      final base = f.tvp.getBasePitch();
      final pitches = f.drive(2000);
      expect(pitches, everyElement(base));
    });
  });

  group('pitch bender', () {
    test('pitchBenderEnabled off ignores getPitchBend', () {
      final f = Fixture(); // bender disabled by default
      f.part.pitchBend = 500;
      final base = f.tvp.getBasePitch();
      expect(f.drive(50), everyElement(base));
    });

    test('pitchBenderEnabled on applies getPitchBend', () {
      final f = Fixture(tweakParam: (p) => p.wg.pitchBenderEnabled = 1);
      final base = f.tvp.getBasePitch();

      f.part.pitchBend = 500;
      expect(f.tvp.nextPitch(), base + 500);
      expect(f.drive(50).last, base + 500);

      f.part.pitchBend = -200;
      expect(f.drive(50).last, base - 200);
    });
  });

  group('startDecay', () {
    test('decays from sustain offset back to base (LFO-only) pitch', () {
      // Sustain offset 17066 as in the envelope test; end level 4 = 50
      // (offset 0), LFO depth 0, decay time[3] = 5.
      final f = Fixture(
        tweakParam: (p) {
          p.pitchEnv.depth = 10;
          for (var i = 0; i < 4; i++) {
            p.pitchEnv.setLevel(i, 100);
          }
          p.pitchEnv.setLevel(0, 50);
          p.pitchEnv.setLevel(4, 50);
          p.pitchEnv.setTime(3, 5);
        },
      );
      final base = f.tvp.getBasePitch();
      final sustain = base + 17066;

      // Reach and settle at sustain, then release.
      f.drive(5000);
      expect(f.tvp.nextPitch(), sustain);

      f.tvp.startDecay();
      final pitches = f.drive(5000);
      expect(pitches.last, base);
      // It moved down from sustain toward base (not stuck, not overshot
      // below base since LFO depth is 0).
      expect(pitches, contains(sustain));
      expect(pitches, everyElement(greaterThanOrEqualTo(base)));
      expect(pitches, everyElement(lessThanOrEqualTo(sustain)));
    });
  });

  group('timer jitter', () {
    test('always-0 jitter processes every 8 samples', () {
      final f = Fixture(); // empty script -> always 0
      f.drive(80);
      // Processes at calls 0,8,...,72 -> 10 jitter draws in 80 calls.
      expect(f.synth.jitterCalls, 10);
    });

    test('scripted jitter stretches the process period', () {
      final f = Fixture();
      f.synth.jitterScript = [3]; // period 8+3 = 11
      f.drive(110);
      // Processes at calls 0,11,...,99 -> 10 draws in 110 calls.
      expect(f.synth.jitterCalls, 10);
    });
  });
}
