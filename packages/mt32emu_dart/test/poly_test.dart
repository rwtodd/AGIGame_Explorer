import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/partial.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/poly.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:test/test.dart';

// Fakes for the Synth/Part slices Poly touches. The synth's system
// parameters live in a real MemParams buffer, as in tva_test.dart.
class FakeSynth extends SynthContext {
  @override
  final SystemParam system;
  final ControlROMFeatureSet features = ControlROMFeatureSet();
  Poly? _abortingPoly;

  FakeSynth(this.system);

  @override
  ControlROMFeatureSet get controlROMFeatures => features;
  @override
  bool isNiceAmpRampEnabled() => false;
  @override
  int getMasterTunePitchDelta() => 0;
  @override
  int nextTvpJitter() => 0;
  @override
  Poly? get abortingPoly => _abortingPoly;
  @override
  set abortingPoly(Poly? value) => _abortingPoly = value;
  @override
  bool isAbortingPoly() => _abortingPoly != null;
}

class FakePart extends PartContext {
  final FakeSynth synth;
  final List<(PolyState, PolyState)> stateChanges = [];
  final List<PolyContext> deactivatedPolys = [];

  FakePart(this.synth);

  @override
  FakeSynth getSynth() => synth;
  @override
  int getVolume() => 100;
  @override
  int getExpression() => 100;
  @override
  int getPitchBend() => 0;
  @override
  int getModulation() => 0;
  @override
  PatchTemp getPatchTemp() => PatchTemp(Uint8List(PatchTemp.size), 0);
  @override
  void polyStateChanged(PolyState oldState, PolyState newState) {
    stateChanges.add((oldState, newState));
  }

  @override
  void partialDeactivated(PolyContext poly) {
    deactivatedPolys.add(poly);
  }
}

/// Recording Partial double. Only the methods Poly calls are
/// overridden; deactivate() mirrors upstream Partial::deactivate by
/// calling back into the owning Poly.
class FakePartial extends Partial {
  bool active = true;
  Poly? poly;
  int startDecayAllCount = 0;
  int startAbortCount = 0;
  int deactivateCount = 0;
  final List<PatchCache> backedUpCaches = [];

  FakePartial(super.synth, super.partialIndex);

  @override
  bool isActive() => active;

  @override
  void deactivate() {
    deactivateCount++;
    if (!active) return;
    active = false;
    poly?.partialDeactivated(this);
  }

  @override
  void startDecayAll() {
    startDecayAllCount++;
  }

  @override
  void startAbort() {
    startAbortCount++;
  }

  @override
  void backupCache(PatchCache cache) {
    backedUpCaches.add(cache);
  }

  @override
  Poly getPoly() => poly!;
}

List<PatchCache> makeCaches() => List.generate(
  4,
  (_) => PatchCache(srcPartial: PartialParam(Uint8List(PartialParam.size), 0)),
);

class Rig {
  final MemParams memParams = MemParams(Uint8List(MemParams.size), 0);
  late final FakeSynth synth;
  late final FakePart part;
  final Poly poly = Poly();
  final List<FakePartial> fakes = [];

  Rig() {
    synth = FakeSynth(memParams.system);
    part = FakePart(synth);
    poly.setPart(part);
  }

  FakePartial makeFake() {
    final fake = FakePartial(synth, fakes.length);
    fake.poly = poly;
    fakes.add(fake);
    return fake;
  }

  List<Partial?> four([Partial? a, Partial? b, Partial? c, Partial? d]) => [
    a,
    b,
    c,
    d,
  ];
}

void main() {
  test('constructor defaults: inactive, key/velocity 255, no part', () {
    final poly = Poly();
    expect(poly.getState(), PolyState.inactive);
    expect(poly.isActive(), isFalse);
    expect(poly.getKey(), 255);
    expect(poly.getVelocity(), 255);
    expect(poly.canSustain(), isFalse);
    expect(poly.getActivePartialCount(), 0);
    expect(poly.part, isNull);
    expect(poly.getNext(), isNull);
  });

  test(
    'reset with zero partials stores key/velocity/sustain, stays inactive',
    () {
      final rig = Rig();
      rig.poly.reset(60, 100, true, rig.four());

      expect(rig.poly.getKey(), 60);
      expect(rig.poly.getVelocity(), 100);
      expect(rig.poly.canSustain(), isTrue);
      expect(rig.poly.getState(), PolyState.inactive);
      expect(rig.poly.isActive(), isFalse);
      expect(rig.poly.getActivePartialCount(), 0);
      expect(rig.part.stateChanges, isEmpty);
    },
  );

  test('reset masks key/velocity to Bit32u', () {
    final rig = Rig();
    rig.poly.reset(0x100000000 + 60, -1, false, rig.four());

    expect(rig.poly.getKey(), 60);
    expect(rig.poly.getVelocity(), 0xffffffff);
    expect(rig.poly.canSustain(), isFalse);
  });

  test('reset with partials enters Playing once and counts them', () {
    final rig = Rig();
    final a = rig.makeFake();
    final b = rig.makeFake();
    rig.poly.reset(64, 90, true, rig.four(a, null, b));

    expect(rig.poly.getState(), PolyState.playing);
    expect(rig.poly.isActive(), isTrue);
    expect(rig.poly.getActivePartialCount(), 2);
    expect(rig.part.stateChanges, [(PolyState.inactive, PolyState.playing)]);
  });

  test('noteOff with pedal held moves Playing -> Held, then refuses', () {
    final rig = Rig();
    rig.poly.reset(60, 100, true, rig.four(rig.makeFake()));

    expect(rig.poly.noteOff(true), isTrue);
    expect(rig.poly.getState(), PolyState.held);
    expect(rig.part.stateChanges.last, (PolyState.playing, PolyState.held));

    expect(rig.poly.noteOff(true), isFalse);
    expect(rig.poly.getState(), PolyState.held);
    expect(rig.fakes[0].startDecayAllCount, 0);
  });

  test('stopPedalHold moves Held -> Releasing and decays partials', () {
    final rig = Rig();
    final a = rig.makeFake();
    rig.poly.reset(60, 100, true, rig.four(a));
    rig.poly.noteOff(true);

    expect(rig.poly.stopPedalHold(), isTrue);
    expect(rig.poly.getState(), PolyState.releasing);
    expect(a.startDecayAllCount, 1);

    expect(rig.poly.stopPedalHold(), isFalse);
    expect(rig.poly.startDecay(), isFalse);
    expect(rig.poly.noteOff(false), isFalse);
  });

  test('noteOff without pedal and startDecay from Playing release', () {
    final rig = Rig();
    final a = rig.makeFake();
    rig.poly.reset(60, 100, false, rig.four(a));

    expect(rig.poly.noteOff(false), isTrue);
    expect(rig.poly.getState(), PolyState.releasing);
    expect(a.startDecayAllCount, 1);
  });

  test('inactive poly refuses noteOff/stopPedalHold/startDecay/startAbort', () {
    final rig = Rig();
    expect(rig.poly.noteOff(true), isFalse);
    expect(rig.poly.noteOff(false), isFalse);
    expect(rig.poly.stopPedalHold(), isFalse);
    expect(rig.poly.startDecay(), isFalse);
    expect(rig.poly.startAbort(), isFalse);
    expect(rig.part.stateChanges, isEmpty);
  });

  test('partialDeactivated counts down, then Inactive + part callback', () {
    final rig = Rig();
    final a = rig.makeFake();
    final b = rig.makeFake();
    rig.poly.reset(60, 100, true, rig.four(a, b));

    rig.poly.partialDeactivated(a);
    expect(rig.poly.getActivePartialCount(), 1);
    expect(rig.poly.getState(), PolyState.playing);
    expect(rig.part.deactivatedPolys, [rig.poly]);

    rig.poly.partialDeactivated(b);
    expect(rig.poly.getActivePartialCount(), 0);
    expect(rig.poly.getState(), PolyState.inactive);
    expect(rig.part.deactivatedPolys, [rig.poly, rig.poly]);
    expect(rig.part.stateChanges.last, (PolyState.playing, PolyState.inactive));
  });

  test('partialDeactivated of a foreign partial still notifies the part', () {
    final rig = Rig();
    rig.poly.reset(60, 100, true, rig.four(rig.makeFake()));
    final foreign = rig.makeFake();

    rig.poly.partialDeactivated(foreign);
    expect(rig.poly.getActivePartialCount(), 1);
    expect(rig.poly.getState(), PolyState.playing);
    expect(rig.part.deactivatedPolys, [rig.poly]);
  });

  test(
    'startAbort marks synth.abortingPoly until last partial deactivates',
    () {
      final rig = Rig();
      final a = rig.makeFake();
      final b = rig.makeFake();
      rig.poly.reset(60, 100, true, rig.four(a, b));

      expect(rig.poly.startAbort(), isTrue);
      expect(a.startAbortCount, 1);
      expect(b.startAbortCount, 1);
      expect(rig.synth.abortingPoly, rig.poly);
      // State is not changed by startAbort itself.
      expect(rig.poly.getState(), PolyState.playing);

      expect(rig.poly.startAbort(), isFalse);

      rig.poly.partialDeactivated(a);
      expect(rig.synth.abortingPoly, rig.poly);
      rig.poly.partialDeactivated(b);
      expect(rig.synth.abortingPoly, isNull);
      expect(rig.poly.getState(), PolyState.inactive);
    },
  );

  test('reset of an active poly deactivates its partials first', () {
    final rig = Rig();
    final a = rig.makeFake();
    final b = rig.makeFake();
    rig.poly.reset(60, 100, true, rig.four(a, b));

    final c = rig.makeFake();
    rig.poly.reset(61, 90, false, rig.four(c));

    expect(a.deactivateCount, 1);
    expect(b.deactivateCount, 1);
    expect(rig.poly.getKey(), 61);
    expect(rig.poly.getVelocity(), 90);
    expect(rig.poly.canSustain(), isFalse);
    expect(rig.poly.getActivePartialCount(), 1);
    expect(rig.poly.getState(), PolyState.playing);
    expect(rig.part.stateChanges, [
      (PolyState.inactive, PolyState.playing),
      (PolyState.playing, PolyState.inactive),
      (PolyState.inactive, PolyState.playing),
    ]);
  });

  test('backupCacheToPartials forwards per-slot caches to partials', () {
    final rig = Rig();
    final a = rig.makeFake();
    final b = rig.makeFake();
    rig.poly.reset(60, 100, true, rig.four(null, a, null, b));

    final caches = makeCaches();
    rig.poly.backupCacheToPartials(caches);

    expect(a.backedUpCaches, [caches[1]]);
    expect(b.backedUpCaches, [caches[3]]);
  });

  test('getNext/setNext form a chain', () {
    final a = Poly();
    final b = Poly();
    final c = Poly();
    a.setNext(b);
    b.setNext(c);
    expect(a.getNext(), b);
    expect(b.getNext(), c);
    expect(c.getNext(), isNull);
    a.setNext(null);
    expect(a.getNext(), isNull);
  });
}
