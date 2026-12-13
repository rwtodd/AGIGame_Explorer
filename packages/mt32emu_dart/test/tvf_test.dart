// Pure-Dart port tests for TVF (munt libmt32emu 2.8.4).
//
// Expected getBaseCutoff values below are computed by hand from the
// upstream calcBaseCutoff formula (TVF.cpp lines 58-111):
//   keyfollowMult21 = [-21,-10,-5,0,2,5,8,10,13,16,18,21,26,32,42,21,21]
//   biasLevelToBiasMult = [85,42,21,16,10,5,2,0,-2,-5,-10,-16,-21,-74,-85]
//   base = (kfMult[tvf.keyfollow]-kfMult[wg.pitchKeyfollow])*(key-60)
//   biasPoint<64: bias=biasPoint+33-key; if bias>0: base += -bias*biasMult[biasLevel]
//   biasPoint>=64: bias=biasPoint-31-key; if bias<0: base += bias*biasMult[biasLevel]
//   base += (cutoff<<4)-800
//   if base>=0: pitchDelta=(basePitch>>4)+base-3584; if >0 base-=pitchDelta
//   elif quirk: if base<=-0x400 base=-400
//   else: if base<-2048 base=-2048
//   result = clamp((base+2056)>>4, <=255) as Bit8u

import 'dart:typed_data';

import 'package:mt32emu_dart/src/la32_ramp.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:mt32emu_dart/src/tables.dart';
import 'package:mt32emu_dart/src/tva.dart';
import 'package:mt32emu_dart/src/tvf.dart';
import 'package:test/test.dart';

class _FakeSynth implements SynthContext {
  _FakeSynth({this.quirkTVFBaseCutoffLimit = false});

  bool quirkTVFBaseCutoffLimit;
  final SystemParam _system = SystemParam(Uint8List(23), 0);

  @override
  SystemParam get system => _system;

  @override
  ControlROMFeatureSet get controlROMFeatures =>
      ControlROMFeatureSet(quirkTVFBaseCutoffLimit: quirkTVFBaseCutoffLimit);

  @override
  bool isNiceAmpRampEnabled() => false;

  @override
  int getMasterTunePitchDelta() => 0;

  @override
  int nextTvpJitter() => 0;
}

class _FakePoly implements PolyContext {
  _FakePoly({this.key = 60, this.sustain = true});

  int key;
  int velocity = 100;
  bool sustain;

  @override
  int getKey() => key;

  @override
  int getVelocity() => velocity;

  @override
  bool canSustain() => sustain;
}

class _FakePartial implements PartialContext {
  _FakePartial(this._synth, this._poly);

  final _FakeSynth _synth;
  final _FakePoly _poly;

  @override
  SynthContext getSynth() => _synth;

  @override
  PolyContext getPoly() => _poly;

  @override
  bool isRingModulatingNoMix() => false;

  @override
  bool isRingModulatingSlave() => false;

  @override
  bool isPCM() => false;

  @override
  ControlROMPCMStruct? getControlROMPCMStruct() => null;

  @override
  TVA getTVA() => throw UnimplementedError('unused in TVF tests');
}

PartialParam _param({
  int cutoff = 50,
  int keyfollow = 7,
  int pitchKeyfollow = 7,
  int biasPoint = 0,
  int biasLevel = 7,
  int envDepth = 100,
  int envVeloSensitivity = 0,
  int envDepthKeyfollow = 0,
  int envTimeKeyfollow = 0,
  List<int> envTime = const [0, 0, 0, 0, 10],
  List<int> envLevel = const [100, 50, 80, 60],
}) {
  final p = PartialParam(Uint8List(PartialParam.size), 0);
  p.tvf.cutoff = cutoff;
  p.tvf.keyfollow = keyfollow;
  p.wg.pitchKeyfollow = pitchKeyfollow;
  p.tvf.biasPoint = biasPoint;
  p.tvf.biasLevel = biasLevel;
  p.tvf.envDepth = envDepth;
  p.tvf.envVeloSensitivity = envVeloSensitivity;
  p.tvf.envDepthKeyfollow = envDepthKeyfollow;
  p.tvf.envTimeKeyfollow = envTimeKeyfollow;
  for (var i = 0; i < 5; i++) {
    p.tvf.setEnvTime(i, envTime[i]);
  }
  for (var i = 0; i < 4; i++) {
    p.tvf.setEnvLevel(i, envLevel[i]);
  }
  return p;
}

int _baseCutoff({
  bool quirk = false,
  int key = 60,
  int basePitch = 0,
  required PartialParam param,
}) {
  final synth = _FakeSynth(quirkTVFBaseCutoffLimit: quirk);
  final poly = _FakePoly(key: key);
  final ramp = LA32Ramp();
  final tvf = TVF(_FakePartial(synth, poly), ramp);
  tvf.reset(param, basePitch);
  return tvf.getBaseCutoff();
}

/// Polls [ramp] until its interrupt fires, then calls
/// [TVF.handleInterrupt]. Returns false if no interrupt within [max].
bool _pollUntilInterrupt(TVF tvf, LA32Ramp ramp, {int max = 5000}) {
  for (var i = 0; i < max; i++) {
    ramp.nextValue();
    if (ramp.checkInterrupt()) {
      tvf.handleInterrupt();
      return true;
    }
  }
  return false;
}

void main() {
  setUpAll(() {
    Tables.instance;
    LA32Ramp.initTables(Tables.instance);
    TVF.initTables(Tables.instance);
  });

  group('getBaseCutoff', () {
    test('neutral: key 60, no keyfollow diff, no bias, cutoff 50', () {
      // base=0; +(50<<4)-800=0; pitchDelta=0+0-3584<0; (0+2056)>>4=128
      expect(_baseCutoff(param: _param()), 128);
    });

    test('cutoff extremes at key 60', () {
      // cutoff 100: base=(1600-800)=800; (800+2056)>>4=178
      expect(_baseCutoff(param: _param(cutoff: 100)), 178);
      // cutoff 0: base=-800; (-800+2056)>>4=78 (1256>>4=78)
      expect(_baseCutoff(param: _param(cutoff: 0)), 78);
    });

    test('tvf keyfollow above pitchKeyfollow at key 72', () {
      // diff=kfMult[11]-kfMult[7]=21-10=11; 11*12=132; (132+2056)>>4=136
      expect(_baseCutoff(key: 72, param: _param(keyfollow: 11)), 136);
      // diff=kfMult[7]-kfMult[11]=-11; -11*12=-132; (1924)>>4=120
      expect(_baseCutoff(key: 72, param: _param(pitchKeyfollow: 11)), 120);
    });

    test('bias below biasPoint (<64 branch)', () {
      // bp=33,key=60: bias=33+33-60=6>0 -> -6*biasMult[0]=-6*85=-510;
      // base=-510; (1546)>>4=96
      expect(_baseCutoff(param: _param(biasPoint: 33, biasLevel: 0)), 96);
    });

    test('bias above biasPoint (>=64 branch), both signs', () {
      // bp=96,key=60: bias=96-31-60=5, not <0, no bias -> 128
      expect(_baseCutoff(param: _param(biasPoint: 96, biasLevel: 0)), 128);
      // bp=96,key=72: bias=-7 -> -7*85=-595; (1461)>>4=91
      expect(
        _baseCutoff(key: 72, param: _param(biasPoint: 96, biasLevel: 0)),
        91,
      );
      // bp=64,key=60,biasLevel=13: bias=-27 -> -27*(-74)=1998;
      // pitchDelta=1998-3584<0; (4054)>>4=253
      expect(_baseCutoff(param: _param(biasPoint: 64, biasLevel: 13)), 253);
    });

    test('negative clamp: quirk off clamps to -2048, quirk on to -400', () {
      // kf diff=kfMult[0]-kfMult[16]=-21-21=-42; *(127-60)=-2814;
      // bp=60<64: bias=60+33-127=-34, no bias; cutoff 0: -800 -> -3614.
      // quirk off: clamp -2048; (8)>>4=0
      final p = _param(
        cutoff: 0,
        keyfollow: 0,
        pitchKeyfollow: 16,
        biasPoint: 60,
        biasLevel: 0,
      );
      expect(_baseCutoff(key: 127, param: p), 0);
      // quirk on: -3614<=-0x400 -> -400; (1656)>>4=103
      expect(_baseCutoff(quirk: true, key: 127, param: p), 103);
    });

    test('basePitch pitchDelta subtraction, and 255 clamp', () {
      // basePitch 80000: >>4=5000; pitchDelta=5000+0-3584=1416>0;
      // base=-1416; (640)>>4=40
      expect(_baseCutoff(basePitch: 80000, param: _param()), 40);
      // kf diff=42*67=2814; cutoff100:+800 -> 3614;
      // pitchDelta=3614-3584=30 -> base=3584; (5640)>>4=352 -> clamp 255
      expect(
        _baseCutoff(
          key: 127,
          param: _param(cutoff: 100, keyfollow: 16, pitchKeyfollow: 0),
        ),
        255,
      );
    });

    test('below-middle key with keyfollow and biasPoint<64', () {
      // kf diff=kfMult[4]-kfMult[7]=2-10=-8; *(48-60)=96
      // bp=20: bias=20+33-48=5>0 -> -5*biasMult[3]=-5*16=-80 -> base=16
      // (2072)>>4=129
      expect(
        _baseCutoff(
          key: 48,
          param: _param(keyfollow: 4, biasPoint: 20, biasLevel: 3),
        ),
        129,
      );
    });
  });

  group('envelope walk', () {
    // velocity=100, envVeloSensitivity=0, key=60, envDepth=100:
    // newLevelMult=(0+109+0)*100>>6=170.
    // Targets: L0=170*100>>8=66, L1=33, L2=53, L3(sustain)=39.

    test('phase walk via interrupts reaches sustain, then done', () {
      final synth = _FakeSynth();
      final poly = _FakePoly(sustain: true);
      final ramp = LA32Ramp();
      final tvf = TVF(_FakePartial(synth, poly), ramp);
      tvf.reset(_param(), 0);

      // Attack -> phase2 -> phase3 -> phase4 -> sustain:
      // 4 ramp completions, each followed by handleInterrupt().
      for (var phase = 0; phase < 4; phase++) {
        expect(
          _pollUntilInterrupt(tvf, ramp),
          isTrue,
          reason: 'ramp for phase ${phase + 1} should complete',
        );
      }
      // Sustain: increment 0, so no interrupt and ramp value holds.
      final held = ramp.nextValue();
      for (var i = 0; i < 20; i++) {
        expect(ramp.nextValue(), held);
        expect(ramp.checkInterrupt(), isFalse);
      }

      // Release pedal: canSustain false + startDecay -> phase release,
      // then its interrupt -> DONE (also silent, increment 0).
      poly.sustain = false;
      tvf.startDecay();
      expect(_pollUntilInterrupt(tvf, ramp), isTrue);
      expect(ramp.nextValue(), 0);
      for (var i = 0; i < 20; i++) {
        expect(ramp.checkInterrupt(), isFalse);
      }
    });

    test('startDecay from sustain targets 0', () {
      final synth = _FakeSynth();
      final poly = _FakePoly(sustain: true);
      final ramp = LA32Ramp();
      final tvf = TVF(_FakePartial(synth, poly), ramp);
      tvf.reset(_param(envTime: const [0, 0, 0, 0, 10]), 0);

      for (var phase = 0; phase < 4; phase++) {
        expect(_pollUntilInterrupt(tvf, ramp), isTrue);
      }
      // In sustain now. Decay to 0 with envTime[4]=10 (increment
      // -10 as Bit8u = 246, descending).
      tvf.startDecay();
      var reachedZero = false;
      var interrupted = false;
      for (var i = 0; i < 5000 && !interrupted; i++) {
        final v = ramp.nextValue();
        if (v == 0) reachedZero = true;
        if (ramp.checkInterrupt()) interrupted = true;
      }
      expect(reachedZero, isTrue);
      expect(interrupted, isTrue);
      expect(ramp.nextValue(), 0);
    });

    test('no sustain: walk goes to release/done without startDecay', () {
      final synth = _FakeSynth();
      final poly = _FakePoly(sustain: false);
      final ramp = LA32Ramp();
      final tvf = TVF(_FakePartial(synth, poly), ramp);
      tvf.reset(_param(), 0);

      // 4 completions reach the sustain check; canSustain() is false,
      // so nextPhase() itself calls startDecay() toward phase 6.
      for (var phase = 0; phase < 4; phase++) {
        expect(_pollUntilInterrupt(tvf, ramp), isTrue);
      }
      // Release ramp (target 0) completes, then DONE is silent at 0.
      expect(_pollUntilInterrupt(tvf, ramp), isTrue);
      expect(ramp.nextValue(), 0);
    });
  });
}
